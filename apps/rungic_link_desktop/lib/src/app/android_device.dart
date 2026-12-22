/// One Android phone as this computer operates it while its screen is on view (docs/124 §7):
/// the navigation keys, rotation, the clipboard and the shared-storage files. The toolbar, the
/// shortcuts, the clipboard sync, the file drop and the files panel only know [AndroidDevice];
/// [LinkAndroidDevice] reaches the phone through Rungic Link, and a later `AdbAndroidDevice`
/// (docs/124 §8, a phone without root) would reach it over adb.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:remote_surface_kit/remote_surface_kit.dart';

import '../protocol/streams.dart';
import '../protocol/wire.dart';

/// FreeRDP's extended-key flag in a packed scancode (as RemoteSurfaceKit's keymap).
const _ext = 0x0100;

/// The phone's own keys, as the PC multimedia keys that mean the same (docs/124 §7.1): Set 1
/// scancodes the Host on the phone maps to Android key codes.
enum AndroidKey {
  back(_ext | 0x6A, '返回'),
  home(_ext | 0x32, '主屏幕'),
  recents(0x3D, '最近任务'),
  menu(_ext | 0x5D, '菜单'),
  volumeUp(_ext | 0x30, '音量 +'),
  volumeDown(_ext | 0x2E, '音量 −'),
  mute(_ext | 0x20, '静音'),
  power(_ext | 0x5E, '电源');

  const AndroidKey(this.scancode, this.label);

  final int scancode;
  final String label;
}

/// A directory entry of the phone's shared storage (`/sdcard`).
class AndroidFile {
  const AndroidFile({required this.name, required this.dir, required this.size, required this.modified});

  factory AndroidFile.fromJson(Map<Object?, Object?> json) => AndroidFile(
    name: json['name'] as String? ?? '',
    dir: json['dir'] == true,
    size: (json['size'] as num?)?.toInt() ?? 0,
    modified: DateTime.fromMillisecondsSinceEpoch((json['mtime'] as num?)?.toInt() ?? 0),
  );

  final String name;
  final bool dir;
  final int size;
  final DateTime modified;
}

/// One directory: [path] relative to the shared storage (`""` is its root).
class AndroidListing {
  const AndroidListing({required this.path, required this.entries, this.truncated = false});

  factory AndroidListing.fromJson(Map<String, Object?> json) => AndroidListing(
    path: json['path'] as String? ?? '',
    entries: [
      for (final e in (json['entries'] as List? ?? const []).whereType<Map<Object?, Object?>>()) AndroidFile.fromJson(e),
    ],
    truncated: json['truncated'] == true,
  );

  final String path;
  final List<AndroidFile> entries;
  final bool truncated;
}

/// Where a file put on the phone goes: `Download`, or installed (an APK).
enum PushTarget { download, install }

/// What the phone did with a file put on it: [path] (`Download/…`) or the installer's [message].
class PushResult {
  const PushResult(this.target, {this.path, this.message});

  final PushTarget target;
  final String? path;
  final String? message;
}

/// Bytes moved so far out of [total].
typedef Progress = void Function(int done, int total);

abstract interface class AndroidDevice {
  /// Presses or releases one of the phone's keys; held keys repeat as the phone sees fit.
  void key(AndroidKey key, {required bool down});

  /// Portrait ↔ landscape (scrcpy's `ROTATE_DEVICE`).
  Future<void> rotate();

  /// Puts [text] on the phone's clipboard; [paste] also pastes it where the phone's focus is.
  Future<void> setClipboard(String text, {bool paste = false});

  /// The phone's clipboard each time it changes, while its screen is on view here.
  Stream<String> get clipboard;

  Future<AndroidListing> list(String path);

  /// Copies the phone's file at [path] into [into]; the file is complete or not there.
  Future<void> pull(String path, File into, {Progress? progress});

  /// Puts [file] on the phone under [name] ([PushTarget.install] only for an `.apk`).
  Future<PushResult> push(File file, {required String name, required PushTarget target, Progress? progress});
}

/// The most UTF-8 bytes scrcpy carries in one clipboard message (2^18 − 14).
const clipboardMaxBytes = (1 << 18) - 14;

/// [AndroidDevice] through Rungic Link: keys on the RDP picture's own input ([surface]),
/// the rest on `rl-ctl/1` ([request], [events]) and `rl-file/1` ([open]) (docs/123 §5.4, §7a).
class LinkAndroidDevice implements AndroidDevice {
  LinkAndroidDevice({
    required this.surface,
    required this.request,
    required Stream<Event> events,
    required this.open,
  }) : clipboard = events.where((e) => e.name == 'android.clipboard').map((e) => e.body['text']).where((t) => t is String).cast<String>();

  final SessionSurface surface;
  final Future<Map<String, Object?>> Function(String op, Map<String, Object?> params) request;
  final OpenStream open;

  @override
  final Stream<String> clipboard;

  @override
  void key(AndroidKey key, {required bool down}) => surface.sendScancode(key.scancode, down);

  @override
  Future<void> rotate() => request('android.rotate', const {});

  @override
  Future<void> setClipboard(String text, {bool paste = false}) =>
      request('android.clipboard.set', {'text': text, if (paste) 'paste': true});

  @override
  Future<AndroidListing> list(String path) async =>
      AndroidListing.fromJson(await request('android.files.list', {'path': path}));

  @override
  Future<void> pull(String path, File into, {Progress? progress}) async {
    final link = await open(Alpn.file, {'op': 'pull', 'path': path});
    final size = (link.header['size'] as num?)?.toInt() ?? -1;
    final part = File('${into.path}.part');
    final sink = part.openWrite();
    var done = 0;
    try {
      await for (final chunk in link.bytes) {
        sink.add(chunk);
        done += chunk.length;
        progress?.call(done, size);
      }
      await sink.close();
      if (done != size) throw LinkError('closed', '只收到 $done / $size 字节');
      await part.rename(into.path);
    } catch (_) {
      await sink.close().catchError((Object _) {});
      if (await part.exists()) await part.delete();
      rethrow;
    } finally {
      link.close();
    }
  }

  @override
  Future<PushResult> push(File file, {required String name, required PushTarget target, Progress? progress}) async {
    final size = await file.length();
    final link = await open(Alpn.file, {'op': 'push', 'name': name, 'size': size, 'target': target.name});
    try {
      // The phone's answer, a line after the last byte (or an error line sooner).
      final answer = utf8.decoder.bind(link.bytes).transform(const LineSplitter()).first;
      var sent = 0;
      var unflushed = 0;
      await for (final chunk in file.openRead()) {
        link.add(chunk);
        sent += chunk.length;
        unflushed += chunk.length;
        if (unflushed >= 1 << 20) {
          await link.flush();
          unflushed = 0;
        }
        progress?.call(sent, size);
      }
      await link.flush();
      final String line;
      try {
        line = await answer;
      } on StateError {
        throw (await link.done) ?? const LinkError('closed', '手机没有回答就断开了');
      }
      final frame = decodeFrame(line);
      if (frame['ok'] != true) throw LinkError.fromJson(frame['error']);
      return PushResult(target, path: frame['path'] as String?, message: frame['message'] as String?);
    } finally {
      link.close();
    }
  }
}

/// Where this computer's own clipboard is read and written: macOS's general pasteboard.
abstract interface class Pasteboard {
  /// Changes each time anything is copied (`NSPasteboard.changeCount`); reading it reads no content.
  Future<int> changeCount();
  Future<String?> readText();
  Future<void> writeText(String text);
}

/// Two-way plain-text clipboard while Android's screen is on view (docs/124 §7.3). The phone's
/// side arrives as pushes (scrcpy's clipboard messages), never polled; this side watches the
/// pasteboard's change count and reads the text only after it changed. Nothing here logs.
class ClipboardSync {
  ClipboardSync(this.device, this.pasteboard, {this.every = const Duration(milliseconds: 400)});

  final AndroidDevice device;
  final Pasteboard pasteboard;
  final Duration every;

  StreamSubscription<String>? _phone;
  Timer? _timer;
  int? _seen;
  String? _last;
  bool _busy = false;

  bool get running => _timer != null;

  /// Starts with both sides as they are: nothing is copied over until one of them changes.
  Future<void> start() async {
    if (running) return;
    _timer = Timer.periodic(every, (_) => unawaited(poll()));
    _phone = device.clipboard.listen((text) => unawaited(_fromPhone(text)));
    _busy = true;                                  // no look before the starting count is known
    try {
      _seen = await _count();
    } finally {
      _busy = false;
    }
  }

  Future<void> stop() async {
    _timer?.cancel();
    _timer = null;
    await _phone?.cancel();
    _phone = null;
    _seen = null;
    _last = null;
  }

  Future<int?> _count() async {
    try {
      return await pasteboard.changeCount();
    } on Object {
      return null;
    }
  }

  /// One look at this computer's pasteboard; sends its text if it changed since the last look.
  Future<void> poll() async {
    if (_busy || !running) return;
    _busy = true;
    try {
      final count = await _count();
      if (count == null || count == _seen) return;
      final first = _seen == null;
      _seen = count;
      if (first) return;                           // the starting count was unknown: not a change
      final text = await pasteboard.readText();
      if (text == null || text.isEmpty || text == _last || !fits(text)) return;
      _last = text;
      await device.setClipboard(text);
    } on Object {
      // The phone's screen closed meanwhile or the phone did not take it: the next change tries again.
    } finally {
      _busy = false;
    }
  }

  Future<void> _fromPhone(String text) async {
    if (!running || text == _last) return;
    _last = text;
    try {
      await pasteboard.writeText(text);
      _seen = await _count();                      // our own write is not a change to send back
    } on Object {
      // left as it was
    }
  }

  /// ⌘V on the picture: this computer's clipboard right now goes to the phone and is pasted
  /// there. False when it holds no text that fits (the phone then pastes its own).
  Future<bool> paste() async {
    final String? text;
    try {
      text = await pasteboard.readText();
    } on Object {
      return false;
    }
    if (text == null || text.isEmpty || !fits(text)) return false;
    _last = text;
    _seen = await _count();
    await device.setClipboard(text, paste: true);
    return true;
  }

  static bool fits(String text) => utf8.encode(text).length <= clipboardMaxBytes;
}

/// A size for people: 812 B, 3.4 MB.
String formatBytes(int bytes) {
  const units = ['B', 'KB', 'MB', 'GB', 'TB'];
  var value = bytes.toDouble();
  var unit = 0;
  while (value >= 1000 && unit < units.length - 1) {
    value /= 1000;
    unit++;
  }
  return unit == 0 ? '$bytes B' : '${value.toStringAsFixed(value >= 100 ? 0 : 1)} ${units[unit]}';
}

/// One file going to or coming from the phone, as the transfer bar shows it.
class Transfer {
  Transfer.push(this.source, {required this.target}) : name = source.uri.pathSegments.last, outgoing = true, path = null;
  Transfer.pull(this.path, this.name) : outgoing = false, source = File(''), target = PushTarget.download;

  final bool outgoing;
  final File source;
  final String? path;
  final String name;
  final PushTarget target;

  int done = 0;
  int total = -1;
  TransferState state = TransferState.waiting;

  /// The result for people: where it went, or why it failed.
  String message = '';

  /// A pulled file's place on this computer, for 在 Finder 中显示.
  File? saved;
}

enum TransferState { waiting, running, done, failed }

/// Puts dropped files on the phone and brings files back, one at a time, in order (docs/124 §7.4).
class Transfers {
  Transfers(this.device, {required this.downloads, this.onChange});

  final AndroidDevice device;

  /// This computer's Downloads folder, where pulled files go.
  final Future<Directory> Function() downloads;
  final void Function()? onChange;

  final items = <Transfer>[];
  Future<void> _queue = Future.value();

  /// Files dropped on the picture: an APK is installed, anything else saved in `Download`. Folders
  /// are refused (one file per transfer).
  List<Transfer> drop(Iterable<String> paths) {
    final added = <Transfer>[];
    for (final path in paths) {
      final file = File(path);
      final target = path.toLowerCase().endsWith('.apk') ? PushTarget.install : PushTarget.download;
      final transfer = Transfer.push(file, target: target);
      if (FileSystemEntity.isDirectorySync(path)) {
        transfer
          ..state = TransferState.failed
          ..message = '文件夹不能放进手机，请放文件';
      } else {
        _run(transfer, () => _push(transfer));
      }
      items.add(transfer);
      added.add(transfer);
    }
    onChange?.call();
    return added;
  }

  /// The phone's file at [path] into this computer's Downloads, under a name not yet taken there.
  Transfer pull(String path) {
    final transfer = Transfer.pull(path, path.split('/').last);
    items.add(transfer);
    _run(transfer, () => _pull(transfer));
    onChange?.call();
    return transfer;
  }

  void clearFinished() {
    items.removeWhere((t) => t.state == TransferState.done || t.state == TransferState.failed);
    onChange?.call();
  }

  void _run(Transfer transfer, Future<void> Function() body) {
    _queue = _queue.then((_) async {
      transfer.state = TransferState.running;
      onChange?.call();
      try {
        await body();
        transfer.state = TransferState.done;
      } on Object catch (e) {
        transfer
          ..state = TransferState.failed
          ..message = e is LinkError && e.message.isNotEmpty ? e.message : '$e';
      }
      onChange?.call();
    });
  }

  void _progress(Transfer transfer, int done, int total) {
    transfer
      ..done = done
      ..total = total;
    onChange?.call();
  }

  Future<void> _push(Transfer t) async {
    final result = await device.push(t.source, name: t.name, target: t.target, progress: (d, n) => _progress(t, d, n));
    t.message = switch (result.target) {
      PushTarget.install => '已安装',
      PushTarget.download => '已存到 ${result.path ?? 'Download'}',
    };
  }

  Future<void> _pull(Transfer t) async {
    final into = await uniqueFile(await downloads(), t.name);
    await device.pull(t.path!, into, progress: (d, n) => _progress(t, d, n));
    t
      ..saved = into
      ..message = '已存到“下载”：${into.uri.pathSegments.last}';
  }
}

/// [name] in [dir], or `name (1).ext`, `name (2).ext`… when taken (as the phone names its copies).
Future<File> uniqueFile(Directory dir, String name) async {
  final dot = name.lastIndexOf('.');
  final (base, ext) = dot > 0 ? (name.substring(0, dot), name.substring(dot)) : (name, '');
  for (var n = 0; ; n++) {
    final file = File('${dir.path}/${n == 0 ? name : '$base ($n)$ext'}');
    if (!await file.exists() && !await File('${file.path}.part').exists()) return file;
  }
}
