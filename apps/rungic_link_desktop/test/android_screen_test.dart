// Android's screen on this computer (docs/124 §7): the emulator's shortcuts and side bar, the
// keyboard through the Mac's input method, the two-way clipboard, and files dropped on the
// picture or pulled from the phone over rl-file/1.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:charcoal_ui/charcoal_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:remote_surface_kit/remote_surface_kit.dart';
import 'package:rungic_link_desktop/src/app/android_device.dart';
import 'package:rungic_link_desktop/src/app/android_keyboard.dart';
import 'package:rungic_link_desktop/src/protocol/connection.dart';
import 'package:rungic_link_desktop/src/protocol/identity.dart';
import 'package:rungic_link_desktop/src/protocol/streams.dart';
import 'package:rungic_link_desktop/src/protocol/wire.dart';
import 'package:rungic_link_desktop/src/ui/android_screen.dart';
import 'package:rungic_link_desktop/src/ui/rungic/rungic.dart';

import 'support/fake_gateway.dart';

/// What the keyboard sends, in order: `+0x1D` a scancode down, `-0x1D` up, `back+`, `rotate`.
class _Sent {
  final log = <String>[];

  late final keyboard = AndroidKeyboard(
    scancode: (code, down) => log.add('${down ? '+' : '-'}0x${code.toRadixString(16)}'),
    androidKey: (key, down) => log.add('${key.name}${down ? '+' : '-'}'),
    command: (command) => log.add(command.name),
  );

  List<String> take() {
    final taken = [...log];
    log.clear();
    return taken;
  }
}

KeyEvent _down(PhysicalKeyboardKey key, [LogicalKeyboardKey? logical]) =>
    KeyDownEvent(physicalKey: key, logicalKey: logical ?? LogicalKeyboardKey.keyA, timeStamp: Duration.zero);

KeyEvent _repeat(PhysicalKeyboardKey key) =>
    KeyRepeatEvent(physicalKey: key, logicalKey: LogicalKeyboardKey.keyA, timeStamp: Duration.zero);

KeyEvent _up(PhysicalKeyboardKey key) =>
    KeyUpEvent(physicalKey: key, logicalKey: LogicalKeyboardKey.keyA, timeStamp: Duration.zero);

/// [keys] pressed in order, then released in reverse.
List<KeyEventResult> _chord(AndroidKeyboard keyboard, List<PhysicalKeyboardKey> keys, {bool textInput = true}) => [
  for (final key in keys) keyboard.handle(_down(key), textInput: textInput),
  for (final key in keys.reversed) keyboard.handle(_up(key), textInput: textInput),
];

class _FakeDevice implements AndroidDevice {
  final phone = StreamController<String>.broadcast();
  final set = <(String, bool)>[];
  final pushed = <(String, PushTarget)>[];

  @override
  Stream<String> get clipboard => phone.stream;

  @override
  Future<void> setClipboard(String text, {bool paste = false}) async => set.add((text, paste));

  @override
  Future<PushResult> push(File file, {required String name, required PushTarget target, Progress? progress}) async {
    pushed.add((name, target));
    progress?.call(1, 1);
    return PushResult(target, path: target == PushTarget.download ? 'Download/$name' : null, message: 'Success');
  }

  @override
  Object? noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakePasteboard implements Pasteboard {
  int count = 1;
  String? text;
  int reads = 0;

  void copy(String value) {
    text = value;
    count++;
  }

  @override
  Future<int> changeCount() async => count;

  @override
  Future<String?> readText() async {
    reads++;
    return text;
  }

  @override
  Future<void> writeText(String value) async => copy(value);
}

class _Surface extends SessionSurface {
  final sent = <(int, bool)>[];

  @override
  void sendScancode(int scancode, bool down) => sent.add((scancode, down));

  @override
  Object? noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  // covers: desktop.rungic-link-android/E4
  test('the Android Emulator’s macOS shortcuts press the phone’s keys and send no Ctrl', () {
    final sent = _Sent();
    final k = sent.keyboard;
    const meta = PhysicalKeyboardKey.metaLeft;
    const shift = PhysicalKeyboardKey.shiftLeft;
    for (final (keys, expected) in [
      ([meta, PhysicalKeyboardKey.backspace], ['back+', 'back-']),
      ([meta, shift, PhysicalKeyboardKey.keyH], ['home+', 'home-']),
      ([meta, PhysicalKeyboardKey.keyO], ['recents+', 'recents-']),
      ([meta, PhysicalKeyboardKey.keyM], ['menu+', 'menu-']),
      ([meta, PhysicalKeyboardKey.keyP], ['power+', 'power-']),
      ([meta, PhysicalKeyboardKey.equal], ['volumeUp+', 'volumeUp-']),
      ([meta, PhysicalKeyboardKey.minus], ['volumeDown+', 'volumeDown-']),
      ([meta, PhysicalKeyboardKey.arrowLeft], ['rotate']),
      ([meta, PhysicalKeyboardKey.arrowRight], ['rotate']),
      ([meta, PhysicalKeyboardKey.keyV], ['paste']),
    ]) {
      expect(_chord(k, keys), everyElement(KeyEventResult.handled), reason: '$keys');
      expect(sent.take(), expected, reason: '$keys');
    }

    // Held: the key repeats on the phone (long press); ⌘ going up lets it go, as macOS may
    // never send the release of a key pressed with ⌘.
    k.handle(_down(meta));
    k.handle(_down(PhysicalKeyboardKey.keyP));
    k.handle(_repeat(PhysicalKeyboardKey.keyP));
    k.handle(_up(meta));
    k.handle(_up(PhysicalKeyboardKey.keyP));
    expect(sent.take(), ['power+', 'power+', 'power-']);

    // Rotation is one step per press, not per repeat.
    k.handle(_down(meta));
    k.handle(_down(PhysicalKeyboardKey.arrowRight));
    k.handle(_repeat(PhysicalKeyboardKey.arrowRight));
    k.handle(_up(PhysicalKeyboardKey.arrowRight));
    k.handle(_up(meta));
    expect(sent.take(), ['rotate']);

    // The toolbar's keys are the PC multimedia keys the Host maps (docs/124 §7.1).
    expect({for (final key in AndroidKey.values) key.name: key.scancode}, {
      'back': 0x16A, 'home': 0x132, 'recents': 0x3D, 'menu': 0x15D,
      'volumeUp': 0x130, 'volumeDown': 0x12E, 'mute': 0x120, 'power': 0x15E,
    });
  });

  // covers: desktop.rungic-link-android/E5
  test('⌘ is Ctrl when it is used, and modifiers go out only with a key that needs them', () {
    final sent = _Sent();
    final k = sent.keyboard;
    const meta = PhysicalKeyboardKey.metaLeft;

    // ⌘ alone, Shift alone: nothing reaches the phone.
    _chord(k, [meta]);
    _chord(k, [PhysicalKeyboardKey.shiftLeft]);
    expect(sent.take(), isEmpty);

    // ⌘A, ⌘C, ⌘Z: Ctrl+A, Ctrl+C, Ctrl+Z (⌘Z is not the emulator's zoom here).
    _chord(k, [meta, PhysicalKeyboardKey.keyA]);
    expect(sent.take(), ['+0x1d', '+0x1e', '-0x1e', '-0x1d']);
    _chord(k, [meta, PhysicalKeyboardKey.keyC, PhysicalKeyboardKey.keyZ]);
    expect(sent.take(), ['+0x1d', '+0x2e', '+0x2c', '-0x2c', '-0x2e', '-0x1d']);

    // ⌘⇧Z: Ctrl+Shift+Z (redo).
    _chord(k, [meta, PhysicalKeyboardKey.shiftLeft, PhysicalKeyboardKey.keyZ]);
    expect(sent.take(), ['+0x1d', '+0x2a', '+0x2c', '-0x2c', '-0x2a', '-0x1d']);

    // macOS lost the key-up of C pressed with ⌘: ⌘ going up still lets go of C, then Ctrl.
    k.handle(_down(meta));
    k.handle(_down(PhysicalKeyboardKey.keyC));
    k.handle(_up(meta));
    expect(k.handle(_up(PhysicalKeyboardKey.keyC)), KeyEventResult.ignored);
    expect(sent.take(), ['+0x1d', '+0x2e', '-0x2e', '-0x1d']);

    // The physical Ctrl key with a letter is a scancode chord, not text for the input method.
    expect(_chord(k, [PhysicalKeyboardKey.controlLeft, PhysicalKeyboardKey.keyC]), everyElement(KeyEventResult.handled));
    expect(sent.take(), ['+0x1d', '+0x2e', '-0x2e', '-0x1d']);

    // Shift+Tab and Shift+arrow (selection) carry Shift.
    _chord(k, [PhysicalKeyboardKey.shiftLeft, PhysicalKeyboardKey.tab]);
    expect(sent.take(), ['+0x2a', '+0xf', '-0xf', '-0x2a']);
  });

  // covers: desktop.rungic-link-android/E5
  test('character keys go to the input method; the rest are scancodes that repeat while held', () {
    final sent = _Sent();
    final k = sent.keyboard;
    final characters = [
      PhysicalKeyboardKey.keyQ, PhysicalKeyboardKey.digit7, PhysicalKeyboardKey.space, PhysicalKeyboardKey.minus,
      PhysicalKeyboardKey.equal, PhysicalKeyboardKey.bracketLeft, PhysicalKeyboardKey.bracketRight,
      PhysicalKeyboardKey.backslash, PhysicalKeyboardKey.semicolon, PhysicalKeyboardKey.quote,
      PhysicalKeyboardKey.backquote, PhysicalKeyboardKey.comma, PhysicalKeyboardKey.period, PhysicalKeyboardKey.slash,
      PhysicalKeyboardKey.intlBackslash, PhysicalKeyboardKey.numpad5, PhysicalKeyboardKey.numpadDecimal,
      PhysicalKeyboardKey.numpadMultiply,
    ];
    for (final key in characters) {
      expect(_chord(k, [key]), everyElement(KeyEventResult.ignored), reason: '$key');
      // Shift and ⌥ shape the character in the input method (A, å), so they stay here too.
      expect(_chord(k, [PhysicalKeyboardKey.altLeft, key]).sublist(1, 3), everyElement(KeyEventResult.ignored));
    }
    expect(k.handle(_down(PhysicalKeyboardKey.capsLock)), KeyEventResult.ignored);
    expect(sent.take(), isEmpty);

    // Without an input method (none attached) characters are plain scancodes.
    _chord(k, [PhysicalKeyboardKey.keyQ], textInput: false);
    expect(sent.take(), ['+0x10', '-0x10']);

    for (final (key, code) in [
      (PhysicalKeyboardKey.enter, '0x1c'), (PhysicalKeyboardKey.backspace, '0xe'),
      (PhysicalKeyboardKey.delete, '0x153'),            // Fn+Delete: forward delete
      (PhysicalKeyboardKey.escape, '0x1'), (PhysicalKeyboardKey.arrowUp, '0x148'),
      (PhysicalKeyboardKey.home, '0x147'), (PhysicalKeyboardKey.pageDown, '0x151'),
      (PhysicalKeyboardKey.f3, '0x3d'), (PhysicalKeyboardKey.f12, '0x58'), (PhysicalKeyboardKey.numpadEnter, '0x11c'),
    ]) {
      expect(_chord(k, [key]), everyElement(KeyEventResult.handled), reason: '$key');
      expect(sent.take(), ['+$code', '-$code'], reason: '$key');
    }

    // Held Backspace repeats as more presses (the Host counts them).
    k.handle(_down(PhysicalKeyboardKey.backspace));
    k.handle(_repeat(PhysicalKeyboardKey.backspace));
    k.handle(_repeat(PhysicalKeyboardKey.backspace));
    k.handle(_up(PhysicalKeyboardKey.backspace));
    expect(sent.take(), ['+0xe', '+0xe', '+0xe', '-0xe']);

    // While the input method composes, every key is its own (Enter picks, Backspace edits).
    expect(k.handle(_down(PhysicalKeyboardKey.enter), composing: true), KeyEventResult.ignored);
    expect(k.handle(_up(PhysicalKeyboardKey.enter), composing: true), KeyEventResult.ignored);
    expect(sent.take(), isEmpty);
  });

  // covers: desktop.rungic-link-android-client/E6
  test('keys from an on-screen keyboard, which have no scan code, are found by their meaning', () {
    // Flutter on Android names a key without a scan code (an input method's Backspace, `adb shell
    // input keyevent`) in its Android plane: 0x11 << 32 | Android key code (KEYCODE_DEL is 67).
    final sent = _Sent();
    final k = sent.keyboard;
    for (final (code, logical, scancode) in [
      (67, LogicalKeyboardKey.backspace, '0xe'),
      (66, LogicalKeyboardKey.enter, '0x1c'),
      (112, LogicalKeyboardKey.delete, '0x153'),
      (21, LogicalKeyboardKey.arrowLeft, '0x14b'),
    ]) {
      final key = PhysicalKeyboardKey(0x1100000000 | code);
      expect(k.handle(_down(key, logical)), KeyEventResult.handled, reason: '$logical');
      expect(
        k.handle(KeyUpEvent(physicalKey: key, logicalKey: logical, timeStamp: Duration.zero)),
        KeyEventResult.handled,
      );
      expect(sent.take(), ['+$scancode', '-$scancode'], reason: '$logical');
    }
    // A key that is neither stays with the input method.
    expect(k.handle(_down(const PhysicalKeyboardKey(0x1100000000 | 29), LogicalKeyboardKey.keyA)),
        KeyEventResult.ignored);
    expect(sent.take(), isEmpty);
  });

  // covers: desktop.rungic-link-android/E5
  test('focus leaving the picture lets go of every key still held on the phone', () {
    final sent = _Sent();
    final k = sent.keyboard;
    k.handle(_down(PhysicalKeyboardKey.metaLeft));
    k.handle(_down(PhysicalKeyboardKey.keyA));
    k.handle(_down(PhysicalKeyboardKey.backspace));
    k.handle(_down(PhysicalKeyboardKey.shiftLeft));
    k.handle(_down(PhysicalKeyboardKey.arrowDown));
    sent.take();
    k.releaseAll();
    expect(sent.take()..sort(), ['-0x150', '-0x1d', '-0x1e', '-0x2a', 'back-']..sort());
    k.handle(_up(PhysicalKeyboardKey.keyA));
    expect(sent.take(), isEmpty);
  });

  // covers: desktop.rungic-link-android/E5
  testWidgets('the input method’s committed text goes to the phone; marked text does not', (tester) async {
    final typed = <String>[];
    final sent = _Sent();
    await tester.pumpWidget(Directionality(
      textDirection: TextDirection.ltr,
      child: AndroidInput(keyboard: sent.keyboard, onText: typed.add, child: const SizedBox.expand()),
    ));
    await tester.pump();
    expect(tester.testTextInput.isVisible, isTrue);

    // Pinyin: marked text while composing, then the chosen characters.
    tester.testTextInput.updateEditingValue(const TextEditingValue(
      text: 'zhong', selection: TextSelection.collapsed(offset: 5), composing: TextRange(start: 0, end: 5)));
    await tester.pump();
    expect(typed, isEmpty);
    final state = tester.state<AndroidInputState>(find.byType(AndroidInput));
    expect(state.composing, isTrue);
    tester.testTextInput.updateEditingValue(const TextEditingValue(text: '中文😀', selection: TextSelection.collapsed(offset: 4)));
    await tester.pump();
    expect(typed, ['中文😀']);
    expect(state.composing, isFalse);

    // Plain letters from the input method, then focus away closes the connection.
    tester.testTextInput.updateEditingValue(const TextEditingValue(text: 'a', selection: TextSelection.collapsed(offset: 1)));
    expect(typed, ['中文😀', 'a']);
    state.focus.unfocus();
    await tester.pump();
    expect(tester.testTextInput.hasAnyClients, isFalse);
  });

  // covers: desktop.rungic-link-android/E4
  testWidgets('a toolbar button holds the phone’s key while pressed', (tester) async {
    final surface = _Surface();
    final device = LinkAndroidDevice(
      surface: surface,
      request: (op, params) async => const {},
      events: const Stream.empty(),
      open: (alpn, header) => throw UnimplementedError(),
    );
    await tester.pumpWidget(CharcoalApp(
      home: CharcoalScaffold(
        body: SizedBox(height: 600, child: AndroidToolbar(device: device, onRotate: () {}, onFiles: () {}, filesOpen: false)),
      ),
    ));
    final back = find.bySemanticsLabel('返回（⌘⌫）');
    expect(back, findsOneWidget);
    final gesture = await tester.startGesture(tester.getCenter(back));
    expect(surface.sent, [(AndroidKey.back.scancode, true)]);
    await gesture.up();
    await tester.pump();
    expect(surface.sent, [(AndroidKey.back.scancode, true), (AndroidKey.back.scancode, false)]);
  });

  // covers: desktop.rungic-link-android-client/E1
  testWidgets('touch-first: the toolbar runs across the bottom, touch-sized, with 键盘 and no Mac shortcuts', (tester) async {
    tester.view.physicalSize = const Size(360, 780);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final surface = _Surface();
    final device = LinkAndroidDevice(
      surface: surface,
      request: (op, params) async => const {},
      events: const Stream.empty(),
      open: (alpn, header) => throw UnimplementedError(),
    );
    var keyboard = 0;
    await tester.pumpWidget(CharcoalApp(
      home: CharcoalScaffold(
        body: Align(
          alignment: Alignment.bottomCenter,
          child: AndroidToolbar(device: device, onRotate: () {}, onFiles: () {}, filesOpen: false,
                                axis: Axis.horizontal, shortcuts: false, onKeyboard: () => keyboard++),
        ),
      ),
    ));
    // The phone's own keys come first, named without ⌘.
    final back = find.bySemanticsLabel('返回');
    expect(back, findsOneWidget);
    expect(find.bySemanticsLabel(RegExp('⌘')), findsNothing);
    final home = tester.getRect(find.bySemanticsLabel('主屏幕'));
    expect(tester.getRect(back).left, lessThan(home.left));
    expect(tester.getRect(back).top, home.top);                       // one row
    expect(tester.getSize(back).width, greaterThanOrEqualTo(RungicTokens.touch));
    expect(tester.getSize(back).height, greaterThanOrEqualTo(RungicTokens.touch));
    await tester.tap(find.bySemanticsLabel('键盘'));
    expect(keyboard, 1);
    final gesture = await tester.startGesture(tester.getCenter(back));
    expect(surface.sent, [(AndroidKey.back.scancode, true)]);
    await gesture.up();
  });

  // covers: desktop.rungic-link-android/E6
  test('the clipboard syncs both ways while on view, without echo, and stops when closed', () async {
    final device = _FakeDevice();
    final pasteboard = _FakePasteboard()..text = 'already here';
    final sync = ClipboardSync(device, pasteboard, every: const Duration(days: 1));
    await sync.start();

    // Nothing is aligned on opening, and an unchanged pasteboard is not read.
    await sync.poll();
    expect(device.set, isEmpty);
    expect(pasteboard.reads, 0);

    pasteboard.copy('from the Mac');
    await sync.poll();
    expect(device.set, [('from the Mac', false)]);

    // The phone's copy lands here once and is not sent back.
    device.phone.add('从手机复制');
    await pumpEventQueue();
    expect(pasteboard.text, '从手机复制');
    await sync.poll();
    expect(device.set, hasLength(1));

    // Over scrcpy's limit: not sent.
    pasteboard.copy('x' * (clipboardMaxBytes + 1));
    await sync.poll();
    expect(device.set, hasLength(1));

    // ⌘V: the Mac's text now, pasted on the phone.
    pasteboard.copy('paste me');
    expect(await sync.paste(), isTrue);
    expect(device.set.last, ('paste me', true));

    await sync.stop();
    pasteboard.copy('after closing');
    device.phone.add('phone after closing');
    await sync.poll();
    await pumpEventQueue();
    expect(device.set.last, ('paste me', true));
    expect(pasteboard.text, 'after closing');
  });

  // covers: desktop.rungic-link-android/E7
  test('a dropped APK is installed, other files go to Download, folders are refused, in order', () async {
    final dir = await Directory.systemTemp.createTemp('rl-drop');
    addTearDown(() => dir.delete(recursive: true));
    final apk = File('${dir.path}/app-release.APK')..writeAsStringSync('apk');
    final photo = File('${dir.path}/photo.jpg')..writeAsStringSync('jpg');
    final device = _FakeDevice();
    final transfers = Transfers(device, downloads: () async => dir);
    final items = transfers.drop([apk.path, photo.path, dir.path]);
    expect(items.last.state, TransferState.failed);
    await pumpEventQueue();
    expect(device.pushed, [('app-release.APK', PushTarget.install), ('photo.jpg', PushTarget.download)]);
    expect([for (final t in items) t.message], ['已安装', '已存到 Download/photo.jpg', '文件夹不能放进手机，请放文件']);
  });

  group('rl-file/1', () {
    final phone = LinkIdentity.generate();
    final computer = LinkIdentity.generate();

    Future<OpenStream> serve(FutureOr<void> Function(GatewayPeer peer) onFile) async {
      final running = await FakeGateway.start(phone, trusted: [computer], onConnection: (peer) {
        expect(peer.alpn, Alpn.file);
        return onFile(peer);
      });
      addTearDown(running.close);
      return (alpn, header) async {
        final connection = await LinkConnection.open(
          Endpoint('127.0.0.1', running.port), alpn, computer, phoneId: phone.id);
        addTearDown(connection.close);
        return connection.startStream(header);
      };
    }

    LinkAndroidDevice device(OpenStream open) => LinkAndroidDevice(
      surface: _Surface(), request: (op, params) async => const {}, events: const Stream.empty(), open: open);

    // covers: desktop.rungic-link-android/E7
    test('push sends the header, exactly the file’s bytes, and returns the phone’s answer', () async {
      final received = BytesBuilder();
      Map<String, Object?>? header;
      final open = await serve((peer) async {
        header = await peer.next();
        final all = Completer<void>();
        peer.raw = (data) {
          received.add(data);
          if (received.length == 300000) all.complete();
        };
        peer.send({'ok': true});
        await all.future;
        peer.send({'ok': true, 'target': 'download', 'path': 'Download/big (1).bin'});
      });
      final dir = await Directory.systemTemp.createTemp('rl-push');
      addTearDown(() => dir.delete(recursive: true));
      final file = File('${dir.path}/big.bin')..writeAsBytesSync(List.generate(300000, (i) => i % 251));
      final progress = <int>[];
      final result = await device(open).push(file, name: 'big.bin', target: PushTarget.download, progress: (d, _) => progress.add(d));
      expect(header, {'op': 'push', 'name': 'big.bin', 'size': 300000, 'target': 'download'});
      expect(received.toBytes(), file.readAsBytesSync());
      expect((result.target, result.path), (PushTarget.download, 'Download/big (1).bin'));
      expect(progress.last, 300000);
    });

    // covers: desktop.rungic-link-android/E7
    test('a failed install reports the installer’s reason', () async {
      final open = await serve((peer) async {
        await peer.next();
        peer.raw = (_) {};
        peer.send({'ok': true});
        await Future<void>.delayed(const Duration(milliseconds: 50));
        peer.send({'ok': false, 'error': {'code': 'failed', 'message': 'INSTALL_FAILED_VERSION_DOWNGRADE'}});
      });
      final dir = await Directory.systemTemp.createTemp('rl-apk');
      addTearDown(() => dir.delete(recursive: true));
      final apk = File('${dir.path}/a.apk')..writeAsStringSync('PK');
      await expectLater(
        device(open).push(apk, name: 'a.apk', target: PushTarget.install),
        throwsA(isA<LinkError>().having((e) => e.message, 'message', 'INSTALL_FAILED_VERSION_DOWNGRADE')),
      );
    });

    // covers: desktop.rungic-link-android/E7
    test('pull writes the whole file under a free name, and nothing when cut short', () async {
      var cut = false;
      final open = await serve((peer) async {
        final header = (await peer.next())!;
        expect(header, {'op': 'pull', 'path': 'DCIM/a.jpg'});
        peer.raw = (_) {};
        peer.socket.add(encodeFrame({'ok': true, 'name': 'a.jpg', 'size': 5}));
        peer.socket.add(utf8.encode(cut ? 'ab' : 'abcde'));
        await peer.socket.close();
      });
      final dir = await Directory.systemTemp.createTemp('rl-pull');
      addTearDown(() => dir.delete(recursive: true));
      File('${dir.path}/a.jpg').writeAsStringSync('older');
      final into = await uniqueFile(dir, 'a.jpg');
      expect(into.path, '${dir.path}/a (1).jpg');
      await device(open).pull('DCIM/a.jpg', into);
      expect(into.readAsStringSync(), 'abcde');

      cut = true;
      final next = await uniqueFile(dir, 'a.jpg');
      await expectLater(device(open).pull('DCIM/a.jpg', next), throwsA(isA<LinkError>()));
      expect(dir.listSync().map((e) => e.uri.pathSegments.last).toSet(), {'a.jpg', 'a (1).jpg'});
    });
  });
}
