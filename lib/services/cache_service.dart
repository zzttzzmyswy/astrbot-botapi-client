// lib/services/cache_service.dart
import 'dart:io' show Platform;
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite/sqflite.dart';
import 'package:path_provider/path_provider.dart';
import '../models/message.dart';
import '../models/history_row.dart';
import '../util/interrupted_marker.dart';

/// 决定一条历史行如何合并：
/// - server_id 已在本地存在 → skip
/// - 存在同内容实时行（live，server_id 为空）→ link（贴 server_id）
/// - 否则 → insert
enum HistoryMergeAction { skip, link, insert }

HistoryMergeAction historyMergePlan({
  required HistoryRow row,
  required Set<int> existingServerIds,
  required bool existingLiveMatch,
}) {
  if (existingServerIds.contains(row.messageId)) return HistoryMergeAction.skip;
  if (existingLiveMatch) return HistoryMergeAction.link;
  return HistoryMergeAction.insert;
}

class CacheService {
  static Future<Database>? _db;

  /// 测试 seams：注入数据库路径（如 inMemoryDatabasePath）绕过平台路径解析。
  /// 生产代码不应用；仅用于单测隔离 DB。
  @visibleForTesting
  static String? dbPathOverride;

  /// 测试 seams：重置单例，使下一次 db 访问重建（用于隔离每个用例的内存库）。
  @visibleForTesting
  static void resetDbForTesting() {
    _db = null;
  }

  // 全部调用者共享打开和迁移过程，避免发布未完成迁移的句柄。
  Future<Database> get db => _db ??= _openReady();

  Future<Database> _openReady() async {
    try {
      final database = await _initDb();
      await _ensureSchema(database);
      return database;
    } catch (_) {
      _db = null;
      rethrow;
    }
  }

  /// 幂等保证 schema：即便 onUpgrade 因故未跑（旧库 user_version 与代码版本错位），
  /// 也补齐 server_id 列与索引，并校正 user_version。避免 mergeHistory 因缺列抛异常。
  Future<void> _ensureSchema(Database db) async {
    final cols = await db.rawQuery('PRAGMA table_info(messages)');
    final names = cols.map((c) => c['name'] as String?).toSet();
    if (!names.contains('server_id')) {
      await db.execute('ALTER TABLE messages ADD COLUMN server_id INTEGER');
    }
    if (!names.contains('session_id')) {
      await db.execute('ALTER TABLE messages ADD COLUMN session_id TEXT');
    }
    if (!names.contains('local_path')) {
      await db.execute('ALTER TABLE messages ADD COLUMN local_path TEXT');
    }
    try {
      await db.execute(
          'CREATE INDEX IF NOT EXISTS idx_messages_session ON messages(session_id)');
      await db.execute(
          'CREATE INDEX IF NOT EXISTS idx_messages_server ON messages(server_id)');
    } catch (_) {}
    await db.execute('PRAGMA user_version = 6');
    // session_id 语义从「账户id」升级为「账户id:会话id」。
    // 在 schema 建立(含 onUpgrade 加列)之后执行,幂等且每次打开都跑:
    // 已迁移的行 instr(':')>0 不受影响;新库无旧行,no-op。
    await _rekeyLegacySessions(db);
  }

  /// 幂等 re-key：session_id 语义从「账户id」升级为「账户id:会话id」。
  /// 账户 id 不含冒号（base36+计数器），故 instr(session_id, ':')=0 精准匹配旧行。
  Future<void> rekeyLegacySessions() async => _rekeyLegacySessions(await db);

  Future<void> _rekeyLegacySessions(Database d) async {
    await d.rawUpdate(
        "UPDATE messages SET session_id = session_id || ':default' "
        "WHERE session_id IS NOT NULL AND instr(session_id, ':') = 0");
  }

  Future<Database> _initDb() {
    if (dbPathOverride != null) {
      return _open(dbPathOverride!);
    }
    return _initPlatformDb();
  }

  Future<Database> _initPlatformDb() async {
    final String dbPath;
    if (Platform.isWindows || Platform.isLinux) {
      // 桌面(FFI)下 getDatabasesPath() 是 CWD 相对(.dart_tool/...),从不同目录启动会丢历史;
      // 改用应用支持目录(稳定、按用户隔离)。移动端沿用系统 databases 目录不变。
      final dir = await getApplicationSupportDirectory();
      dbPath = dir.path;
    } else {
      dbPath = await getDatabasesPath();
    }
    return _open('$dbPath/astrbot_messages.db');
  }

  Future<Database> _open(String path) => openDatabase(
        path,
        version: 6,
        onCreate: (db, version) async {
          await db.execute('''
          CREATE TABLE messages (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            msg_type TEXT NOT NULL,
            content TEXT,
            attachment_id TEXT,
            local_path TEXT,
            is_from_me INTEGER NOT NULL,
            status TEXT NOT NULL,
            created_at INTEGER NOT NULL,
            session_id TEXT,
            server_id INTEGER
          )
        ''');
          await _dedupMessages(db);
          await _buildSessionIndex(db);
          await _buildServerIndex(db);
        },
        onUpgrade: (db, oldV, newV) async {
          if (oldV < 2) {
            await db.execute('ALTER TABLE messages ADD COLUMN local_path TEXT');
          }
          if (oldV < 4) {
            // 一次性清理存量重复行（详见 _dedupMessages）。
            await _dedupMessages(db);
          }
          if (oldV < 5) {
            // 多会话：消息按 session_id 分区。
            await db.execute('ALTER TABLE messages ADD COLUMN session_id TEXT');
            await _buildSessionIndex(db);
          }
          if (oldV < 6) {
            // botapi：历史行带 server_id（int），用于去重。
            await db.execute('ALTER TABLE messages ADD COLUMN server_id INTEGER');
            await _buildServerIndex(db);
          }
        },
      );


  Future<void> _buildSessionIndex(Database db) async {
    try {
      await db.execute(
          'CREATE INDEX IF NOT EXISTS idx_messages_session ON messages(session_id)');
    } catch (_) {}
  }

  Future<void> _buildServerIndex(Database db) async {
    try {
      await db.execute(
          'CREATE INDEX IF NOT EXISTS idx_messages_server ON messages(server_id)');
    } catch (_) {}
  }

  /// 迁移标记：若 config 迁移设置了 wipe 标记，清空消息表并清标记。
  Future<void> wipeIfFlagged(SharedPreferences prefs) async {
    if (prefs.getBool('botapi_wipe_messages') == true) {
      await clearAll();
      await prefs.remove('botapi_wipe_messages');
    }
  }

  /// 回填：把 session_id 为 NULL 的存量行归到指定 account_id（升级用）。
  Future<void> backfillSession(String accountId) async {
    final d = await db;
    await d.rawUpdate(
        'UPDATE messages SET session_id = ? WHERE session_id IS NULL',
        [accountId]);
  }

  /// 新会话首条消息：在服务端回传 id 之前插入的消息 session_id 为空，
  /// 服务端回传后用本方法把它们「认领」到新 account_id。
  Future<void> adoptOrphans(String accountId) async {
    final d = await db;
    await d.rawUpdate(
        "UPDATE messages SET session_id = ? WHERE session_id IS NULL OR session_id = ''",
        [accountId]);
  }

  Future<void> _dedupMessages(Database db) async {
    await db.execute('''
      DELETE FROM messages WHERE id NOT IN (
        SELECT MIN(id) FROM messages
        GROUP BY is_from_me, msg_type, COALESCE(content, ''),
                 COALESCE(attachment_id, ''), created_at / 300000
      )
    ''');
  }

  Future<int> insertMessage(LocalMessage msg, {String? accountId}) async {
    final d = await db;
    return d.insert('messages', msg.toMap()..['session_id'] = accountId);
  }

  /// 插入 bot 文本消息，若近 5 分钟内已存在相同内容(!is_from_me)则跳过。
  /// 返回是否真正插入（false=已存在被去重）。调用方据此决定是否入内存列表，
  /// 保证内存 state.messages 与 DB 去重一致，避免「两条→几秒后刷新为一条」。
  Future<bool> upsertBotText(LocalMessage msg, {String? accountId}) async {
    final d = await db;
    bool inserted = false;
    await d.transaction((txn) async {
      final rows = await txn.query(
        'messages',
        where:
            'is_from_me = 0 AND msg_type = ? AND content = ? AND created_at > ? AND session_id IS ?',
        whereArgs: [
          msg.msgType,
          msg.content ?? '',
          msg.createdAt - 300000,
          accountId,
        ],
        limit: 1,
      );
      if (rows.isEmpty) {
        await txn.insert('messages', msg.toMap()..['session_id'] = accountId);
        inserted = true;
      }
    });
    return inserted;
  }

  Future<bool> hasAttachmentId(String id, {String? accountId}) async {
    final d = await db;
    final rows = await d.query('messages',
        where: 'attachment_id = ? AND session_id IS ?',
        whereArgs: [id, accountId],
        limit: 1);
    return rows.isNotEmpty;
  }

  /// 晚到的回执只能修改原分区的现有记录，不能复活已删除的消息。
  Future<void> setOutboundStatus(
      String key, int createdAt, MessageStatus status) async {
    final d = await db;
    await d.update('messages', {'status': status.name},
        where:
            'session_id = ? AND created_at = ? AND is_from_me = 1 AND server_id IS NULL',
        whereArgs: [key, createdAt]);
  }

  /// 媒体状态更新不能覆盖同毫秒落库的其他类型或方向的消息。
  Future<void> upsert(LocalMessage msg, {String? accountId}) async {
    final d = await db;
    await d.transaction((txn) async {
      final rows = await txn.query('messages',
          where:
              'created_at = ? AND session_id IS ? AND msg_type = ? AND is_from_me = ?',
          whereArgs: [
            msg.createdAt,
            accountId,
            msg.msgType,
            msg.isFromMe ? 1 : 0
          ],
          limit: 1);
      if (rows.isEmpty) {
        await txn.insert('messages', msg.toMap()..['session_id'] = accountId);
      } else {
        await txn.update('messages', msg.toMap()..['session_id'] = accountId,
            where: 'id = ?', whereArgs: [rows.first['id']]);
      }
    });
  }

  /// 读取指定账户的消息。[limit] 为 null 时加载全部；返回按时间正序。
  ///
  /// 同秒历史按服务端 id 排序（旧页可能后到），实时行再按本地 id 排序。
  Future<List<LocalMessage>> getMessages(
      {String? accountId, int? limit, int offset = 0}) async {
    final d = await db;
    const order = 'created_at DESC, server_id DESC, id DESC';
    final rows = accountId == null
        ? await d.query('messages', orderBy: order, limit: limit, offset: offset)
        : await d.query('messages',
            where: 'session_id IS ?',
            whereArgs: [accountId],
            orderBy: order,
            limit: limit,
            offset: offset);
    return rows.map((r) => LocalMessage.fromMap(r)).toList().reversed.toList();
  }

  /// 删除指定账户的全部消息（删除账户时调用）。
  /// session_id 已语义化为「账户id:会话id」,故按前缀级联删除该账户的全部会话。
  Future<void> clearSession(String accountId) async {
    final d = await db;
    await d.delete('messages',
        where: 'session_id = ? OR session_id LIKE ?',
        whereArgs: [accountId, '$accountId:%']);
  }

  /// 下载管理页删除本地文件后清空消息表的 local_path 引用：
  /// 气泡不再指向缺失文件，点击可重新下载。
  Future<int> clearLocalPath(String path) async {
    final d = await db;
    return d.update('messages', {'local_path': ''},
        where: 'local_path = ?', whereArgs: [path]);
  }

  /// 合并 botapi 历史行：按 server_id 去重；已存在同内容实时行则贴 server_id；
  /// 全新则插入。返回合并后该账户的最大 server_id（用于 stream since 游标）。
  Future<int> mergeHistory(List<HistoryRow> rows, {required String accountId}) async {
    if (rows.isEmpty) return 0;
    final d = await db;
    final maxId =
        await d.transaction((txn) => _mergeRows(txn, rows, accountId));
    await reconcileInterruptedPlaceholders(accountId: accountId);
    return maxId;
  }

  Future<int> _mergeRows(
      Transaction d, List<HistoryRow> rows, String accountId) async {
    int maxId = 0;
    for (final row in rows) {
      if (row.messageId > maxId) maxId = row.messageId;
      final existing = await d.query('messages',
          where: 'session_id = ? AND server_id = ?',
          whereArgs: [accountId, row.messageId],
          limit: 1);
      if (existing.isNotEmpty) continue; // skip
      // 查同内容实时行（server_id 为空,内容+角色匹配,取最近一条）。
      // 不再用单向 5 分钟时间窗:服务端时钟超前客户端>5min 时窗失效,
      // 会插入重复行(实测「两条→刷新为一条」)。server_id IS NULL 已限定为
      // 未贴 id 的实时行(多为本回合刚落库),按内容+角色匹配足够且时钟鲁棒。
      final live = await d.query('messages',
          where:
              'session_id = ? AND server_id IS NULL AND is_from_me = ? AND msg_type = ? AND content = ?',
          whereArgs: [
            accountId,
            row.role == 'user' ? 1 : 0,
            row.type,
            row.content,
          ],
          orderBy: 'created_at DESC',
          limit: 1);
      if (live.isNotEmpty) {
        // 服务端已有该行 → 本地行必然已送达：同时把残留的 pending/error 置 sent，
        // 否则重启后从库里读出的旧消息一直停在「发送中」。
        await d.update('messages', {'server_id': row.messageId, 'status': 'sent'},
            where: 'id = ?', whereArgs: [live.first['id']]);
      } else {
        // 服务端时间戳只到秒，而同一轮里先到的行（如已贴 id 的本地用户消息）
        // 带毫秒。直接用 秒*1000 会让后发生的行排到先发生的行前面（实测工具
        // 状态跑到触发它的用户消息之上）。以服务端行序为准：不早于任何
        // server_id 更小的已存行。
        var createdAt = row.timestamp * 1000;
        final prev = await d.rawQuery(
            'SELECT MAX(created_at) AS m FROM messages '
            'WHERE session_id = ? AND server_id IS NOT NULL AND server_id < ?',
            [accountId, row.messageId]);
        final prevMax = (prev.first['m'] as num?)?.toInt();
        if (prevMax != null &&
            prevMax > createdAt &&
            prevMax - createdAt < 1000) {
          createdAt = prevMax;
        }
        await d.insert('messages', {
          'msg_type': row.type, // text | thinking | tool_status（与实时一致）
          'content': row.content,
          'is_from_me': row.role == 'user' ? 1 : 0,
          'status': 'sent',
          'created_at': createdAt,
          'session_id': accountId,
          'server_id': row.messageId,
        });
      }
    }
    return maxId;
  }

  /// 清除被完整 bot 回复覆盖的「中断占位行」。
  ///
  /// 熄屏等场景下 SSE 中途断开,`ChatNotifier._flushInterruptedStream` 把半截
  /// 流式文本加 [kInterruptedSuffix] 落库为占位行。重连/历史对齐随后又拿到
  /// 完整回复(实时 final 或历史行),因占位行带后缀、content 不同,既有按
  /// content 精确去重命中不了,导致「一条中断半截 + 一条完整」并存。本方法:
  /// 占位行去后缀得到的半截,若是某条完整 bot text 行的前缀(流式 delta 累积
  /// 本就是完整回复的开头),则占位行已被覆盖,删除之。无完整行覆盖(真断连、
  /// agent 未完成)时占位行保留,用户仍能看到中断提示。每次 mergeHistory
  /// 末尾自动调用;`ChatNotifier._commitBotText` 在实时 final 到达时也调用。
  Future<int> reconcileInterruptedPlaceholders({required String accountId}) async {
    final d = await db;
    final placeholders = await d.query(
      'messages',
      where:
          "session_id IS ? AND is_from_me = 0 AND msg_type = 'text' AND content LIKE ?",
      whereArgs: [accountId, '%$kInterruptedSuffix'],
    );
    if (placeholders.isEmpty) return 0;
    // 候选覆盖源:同账户全部 bot text 行,排除其它占位行(后缀结尾)。
    final fulls = await d.query(
      'messages',
      where: "session_id IS ? AND is_from_me = 0 AND msg_type = 'text'",
      whereArgs: [accountId],
    );
    final fullContents = fulls
        .map((r) => r['content'] as String?)
        .whereType<String>()
        .where((c) => !isInterruptedPlaceholder(c))
        .toList();
    if (fullContents.isEmpty) return 0;
    int removed = 0;
    for (final p in placeholders) {
      final prefix = interruptedPrefix(p['content'] as String?);
      if (prefix == null || prefix.isEmpty) continue;
      if (fullContents.any((f) => f.startsWith(prefix))) {
        await d.delete('messages', where: 'id = ?', whereArgs: [p['id']]);
        removed++;
      }
    }
    return removed;
  }

  /// 消息总数（按账户过滤）。用于判断是否还有更多历史可加载。
  Future<int> getMessageCount({String? accountId}) async {
    final d = await db;
    final result = accountId == null
        ? await d.rawQuery('SELECT COUNT(*) AS cnt FROM messages')
        : await d.rawQuery(
            'SELECT COUNT(*) AS cnt FROM messages WHERE session_id = ?',
            [accountId]);
    return (result.first['cnt'] as int?) ?? 0;
  }

  /// 当前账户本地最大 server_id（用于 stream since 游标；无则 0）。
  Future<int> maxServerId(String accountId) async {
    final d = await db;
    final rows = await d.rawQuery(
        'SELECT MAX(server_id) AS m FROM messages WHERE session_id = ?', [accountId]);
    final m = rows.first['m'];
    return (m as num?)?.toInt() ?? 0;
  }

  Future<void> clearAll() async {
    final d = await db;
    await d.delete('messages');
  }

  Future<void> close() async {
    await (await _db)?.close();
    _db = null;
  }
}
