/// What the remote desktop adds around Android's screen (docs/124 §7): the keyboard with the
/// Mac's input method, the emulator-style toolbar, the files panel and the transfer bar.
library;

import 'dart:async';
import 'dart:io';

import 'package:charcoal_ui/charcoal_ui.dart' show CharcoalTooltip;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../app/android_device.dart';
import '../app/android_keyboard.dart';
import 'rungic/rungic.dart';

/// Holds the keyboard for Android's picture: keys go through [keyboard]; characters go to the
/// Mac's input method (a text input connection open while focused) and its committed text to
/// [onText]. A click on the picture takes the focus; the picture itself never does
/// (SessionView with `canRequestFocus: false`).
class AndroidInput extends StatefulWidget {
  const AndroidInput({
    required this.keyboard,
    required this.onText,
    required this.child,
    this.onFocusChange,
    this.autofocus = true,
    this.focusOnTap = true,
    super.key,
  });

  final AndroidKeyboard keyboard;
  final ValueChanged<String> onText;
  final ValueChanged<bool>? onFocusChange;
  final bool autofocus;

  /// A press on the picture takes the keyboard (a Mac). Off where the keyboard is on the screen
  /// (LinkCapabilities.touchFirst): a tap is the phone's, and the toolbar's 键盘 opens it.
  final bool focusOnTap;
  final Widget child;

  @override
  State<AndroidInput> createState() => AndroidInputState();
}

class AndroidInputState extends State<AndroidInput> with TextInputClient {
  final focus = FocusNode(debugLabel: 'Android keyboard');
  TextInputConnection? _connection;
  TextEditingValue _value = TextEditingValue.empty;

  /// The toolbar's 键盘: opens the keyboard for the picture, or closes it.
  void toggleKeyboard() {
    if (focus.hasFocus) {
      focus.unfocus();
    } else {
      focus.requestFocus();
    }
  }

  /// The input method has marked text: every key is its own until it commits.
  bool get composing => _value.composing.isValid && !_value.composing.isCollapsed;

  @override
  void dispose() {
    _detach();
    widget.keyboard.releaseAll();
    focus.dispose();
    super.dispose();
  }

  void _focusChanged(bool focused) {
    if (focused) {
      _attach();
    } else {
      _detach();
      widget.keyboard.releaseAll();
    }
    widget.onFocusChange?.call(focused);
  }

  void _attach() {
    if (_connection?.attached ?? false) return;
    _value = TextEditingValue.empty;
    _connection = TextInput.attach(
      this,
      const TextInputConfiguration(
        autocorrect: false,
        enableSuggestions: false,
        enableIMEPersonalizedLearning: false,
        inputAction: TextInputAction.newline,
        inputType: TextInputType.multiline,
      ),
    )
      ..setEditingState(_value)
      ..show();
    WidgetsBinding.instance.addPostFrameCallback((_) => _placeCandidates());
  }

  void _detach() {
    _connection?.close();
    _connection = null;
    _value = TextEditingValue.empty;
  }

  /// The input method's candidate window opens at the picture's lower left.
  void _placeCandidates() {
    final box = context.findRenderObject();
    final connection = _connection;
    if (box is! RenderBox || !box.hasSize || connection == null || !connection.attached) return;
    connection
      ..setEditableSizeAndTransform(box.size, box.getTransformTo(null))
      ..setComposingRect(Rect.fromLTWH(0, box.size.height - 24, 1, 24))
      ..setCaretRect(Rect.fromLTWH(0, box.size.height - 24, 1, 24));
  }

  KeyEventResult _key(FocusNode node, KeyEvent event) =>
      widget.keyboard.handle(event, composing: composing, textInput: _connection?.attached ?? false);

  @override
  TextEditingValue? get currentTextEditingValue => _value;

  @override
  AutofillScope? get currentAutofillScope => null;

  /// Committed text goes to the phone and the field empties again; marked text stays here.
  @override
  void updateEditingValue(TextEditingValue value) {
    if (value.composing.isValid && !value.composing.isCollapsed) {
      _value = value;
      return;
    }
    _value = TextEditingValue.empty;
    if (value.text.isNotEmpty) {
      widget.onText(value.text);
      _connection?.setEditingState(_value);
    }
  }

  @override
  void performAction(TextInputAction action) {}

  @override
  void performPrivateCommand(String action, Map<String, dynamic> data) {}

  @override
  void updateFloatingCursor(RawFloatingCursorPoint point) {}

  @override
  void showAutocorrectionPromptRect(int start, int end) {}

  @override
  void connectionClosed() {
    _connection = null;
    _value = TextEditingValue.empty;
  }

  @override
  Widget build(BuildContext context) => Focus(
    focusNode: focus,
    autofocus: widget.autofocus,
    onKeyEvent: _key,
    onFocusChange: _focusChanged,
    child: Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: widget.focusOnTap ? (_) => focus.requestFocus() : null,
      child: widget.child,
    ),
  );
}

/// One toolbar button that presses on pointer down and releases on pointer up, so holding it
/// holds the phone's key. It never takes the keyboard from the picture.
class _HoldButton extends StatefulWidget {
  const _HoldButton({required this.icon, required this.label, this.onDown, this.onUp, this.onTap, this.selected = false});

  final String icon;
  final String label;
  final VoidCallback? onDown;
  final VoidCallback? onUp;
  final VoidCallback? onTap;
  final bool selected;

  @override
  State<_HoldButton> createState() => _HoldButtonState();
}

class _HoldButtonState extends State<_HoldButton> {
  /// The key is down on the phone because of a pointer on this button.
  bool _holding = false;

  /// The press came from a pointer (its down and up were sent), not from accessibility.
  bool _byPointer = false;

  void _up() {
    if (!_holding) return;
    _holding = false;
    widget.onUp?.call();
  }

  @override
  Widget build(BuildContext context) => CharcoalTooltip(
    message: widget.label,
    child: Listener(
      onPointerDown: (_) {
        if (widget.onDown == null) return;
        _holding = _byPointer = true;
        widget.onDown!();
      },
      onPointerUp: (_) => _up(),
      onPointerCancel: (_) => _up(),
      child: RIconButton(
        icon: widget.icon,
        label: widget.label,
        checked: widget.selected,
        canRequestFocus: false,
        onPressed: () {
          if (widget.onTap != null) {
            widget.onTap!();
          } else if (_byPointer) {
            _byPointer = false;
          } else if (widget.onDown != null) {
            widget.onDown!();                    // activated without a pointer (accessibility)
            widget.onUp?.call();
          }
        },
      ),
    ),
  );
}

/// The emulator's side bar: power, volume, rotate, back, home, recents, menu, then files. Across
/// the bottom of a compact window instead ([axis] horizontal): the phone's own keys first, the
/// rest scrolling, every button touch-sized. [onKeyboard] adds 键盘 where the keyboard is on the
/// screen; [shortcuts] names the Mac's shortcut in each label where there are any.
class AndroidToolbar extends StatelessWidget {
  const AndroidToolbar({
    required this.device,
    required this.onRotate,
    required this.onFiles,
    required this.filesOpen,
    this.axis = Axis.vertical,
    this.onKeyboard,
    this.keyboardOpen = false,
    this.shortcuts = true,
    super.key,
  });

  final AndroidDevice device;
  final VoidCallback onRotate;
  final VoidCallback onFiles;
  final bool filesOpen;
  final Axis axis;
  final VoidCallback? onKeyboard;
  final bool keyboardOpen;
  final bool shortcuts;

  String _label(String name, Object shortcut) => shortcuts ? '$name（${shortcutLabels[shortcut]}）' : name;

  Widget _key(AndroidKey key, String icon) => _HoldButton(
    icon: icon,
    label: _label(key.label, key),
    onDown: () => device.key(key, down: true),
    onUp: () => device.key(key, down: false),
  );

  @override
  Widget build(BuildContext context) {
    final rotate = _HoldButton(icon: 'rotate', label: _label('旋转', AndroidCommand.rotate), onTap: onRotate);
    final files = _HoldButton(icon: 'folder', label: '手机上的文件', onTap: onFiles, selected: filesOpen);
    final keyboard = onKeyboard == null
        ? null
        : _HoldButton(icon: 'keyboard', label: keyboardOpen ? '收起键盘' : '键盘', onTap: onKeyboard, selected: keyboardOpen);
    if (axis == Axis.horizontal) {
      return SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: RungicTokens.spaceS, vertical: RungicTokens.spaceXs),
        child: Row(
          children: [
            _key(AndroidKey.back, 'back'),
            _key(AndroidKey.home, 'home'),
            _key(AndroidKey.recents, 'recents'),
            ?keyboard,
            const SizedBox(width: RungicTokens.spaceM),
            _key(AndroidKey.volumeDown, 'volume-down'),
            _key(AndroidKey.volumeUp, 'volume-up'),
            _key(AndroidKey.power, 'power'),
            rotate,
            _key(AndroidKey.menu, 'menu'),
            files,
          ],
        ),
      );
    }
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: RungicTokens.spaceXs, vertical: RungicTokens.spaceS),
      child: Column(
        children: [
          _key(AndroidKey.power, 'power'),
          _key(AndroidKey.volumeUp, 'volume-up'),
          _key(AndroidKey.volumeDown, 'volume-down'),
          rotate,
          const SizedBox(height: RungicTokens.spaceM),
          _key(AndroidKey.back, 'back'),
          _key(AndroidKey.home, 'home'),
          _key(AndroidKey.recents, 'recents'),
          _key(AndroidKey.menu, 'menu'),
          ?keyboard,
          const Spacer(),
          files,
        ],
      ),
    );
  }
}

/// Under the phone's desktop on a touch device: 键盘 opens the on-screen keyboard for the picture
/// (or closes it), as on Android's toolbar.
class KeyboardBar extends StatelessWidget {
  const KeyboardBar({required this.open, required this.onToggle, super.key});

  final bool open;
  final VoidCallback onToggle;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: RungicTokens.spaceS, vertical: RungicTokens.spaceXs),
    child: Row(
      children: [
        _HoldButton(icon: 'keyboard', label: open ? '收起键盘' : '键盘', onTap: onToggle, selected: open),
      ],
    ),
  );
}

/// Browses the phone's shared storage from `/sdcard` down; a file is saved to this computer's
/// Downloads with 存到 Mac ([saveLabel]).
class FilesPanel extends StatefulWidget {
  const FilesPanel({required this.device, required this.transfers, required this.onClose, this.saveLabel = '存到 Mac', super.key});

  final String saveLabel;

  final AndroidDevice device;
  final Transfers transfers;
  final VoidCallback onClose;

  @override
  State<FilesPanel> createState() => _FilesPanelState();
}

class _FilesPanelState extends State<FilesPanel> {
  String _path = '';
  AndroidListing? _listing;
  String? _problem;
  bool _loading = false;

  @override
  void initState() {
    super.initState();
    unawaited(_open(''));
  }

  Future<void> _open(String path) async {
    setState(() {
      _path = path;
      _loading = true;
      _problem = null;
    });
    try {
      final listing = await widget.device.list(path);
      if (!mounted || path != _path) return;
      setState(() {
        _listing = listing;
        _loading = false;
      });
    } on Object catch (e) {
      if (!mounted || path != _path) return;
      setState(() {
        _loading = false;
        _problem = '$e';
      });
    }
  }

  String _join(String name) => _path.isEmpty ? name : '$_path/$name';

  @override
  Widget build(BuildContext context) {
    final parts = _path.isEmpty ? const <String>[] : _path.split('/');
    final listing = _listing;
    return ColoredBox(
      color: RungicTheme.of(context).colors.side,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          RPageHeader(
            title: parts.isEmpty ? '内部存储' : parts.last,
            subtitle: parts.isEmpty ? null : '内部存储 / ${parts.join(' / ')}',
            leading: parts.isEmpty
                ? null
                : RIconButton(icon: 'back', label: '上一层', onPressed: () => _open(parts.sublist(0, parts.length - 1).join('/'))),
            actions: [RIconButton(icon: 'close', label: '关闭文件面板', onPressed: widget.onClose)],
          ),
          Expanded(
            child: switch ((_loading, _problem, listing)) {
              (true, _, _) => const REmptyState(busy: true, message: '正在列出手机上的文件…'),
              (_, final String problem, _) => REmptyState(
                icon: 'alert',
                message: '没有列出文件',
                detail: problem,
                action: RPillButton(label: '再试一次', onPressed: () => _open(_path)),
              ),
              (_, _, final AndroidListing l) when l.entries.isEmpty => const REmptyState(icon: 'folder', message: '这个文件夹是空的'),
              (_, _, final AndroidListing l) => SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(RungicTokens.spaceS, 0, RungicTokens.spaceS, RungicTokens.spaceL),
                child: RListGroup(
                  children: [
                    for (final entry in l.entries)
                      RListRow(
                        title: entry.name,
                        leading: RIcon(entry.dir ? 'folder' : 'file', size: RungicTokens.iconL),
                        subtitle: entry.dir ? null : formatBytes(entry.size),
                        accessory: entry.dir ? RAccessory.chevron : RAccessory.none,
                        onTap: entry.dir ? () => _open(_join(entry.name)) : null,
                        trailing: entry.dir
                            ? null
                            : (_) => RIconButton(
                                icon: 'download',
                                label: '${widget.saveLabel}：${entry.name}',
                                small: true,
                                onPressed: () => widget.transfers.pull(_join(entry.name)),
                              ),
                      ),
                    if (l.truncated) const RListRow(title: '只列出了前 2000 项'),
                  ],
                ),
              ),
              _ => const SizedBox.shrink(),
            },
          ),
        ],
      ),
    );
  }
}

/// Files on their way, one row each: name, bytes so far, then where they went or why not.
class TransferBar extends StatelessWidget {
  const TransferBar({required this.transfers, required this.onReveal, this.revealLabel = '在 Finder 中显示', super.key});

  final String revealLabel;

  final Transfers transfers;
  /// 在 Finder 中显示; null where files cannot be shown (LinkCapabilities.revealFiles).
  final ValueChanged<File>? onReveal;

  @override
  Widget build(BuildContext context) {
    final t = RungicTheme.of(context);
    final c = t.colors;
    final items = transfers.items;
    final finished = items.every((t) => t.state == TransferState.done || t.state == TransferState.failed);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: RungicTokens.spaceL, vertical: RungicTokens.spaceXs),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final item in items.length > 4 ? items.sublist(items.length - 4) : items)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: RungicTokens.spaceXs),
              child: Row(
                children: [
                  RIcon(
                    switch (item.state) {
                      TransferState.done => 'check',
                      TransferState.failed => 'alert',
                      _ => item.outgoing ? 'upload' : 'download',
                    },
                    size: RungicTokens.iconM,
                    color: switch (item.state) {
                      TransferState.done => c.positive,
                      TransferState.failed => c.negative,
                      _ => c.text,
                    },
                  ),
                  const SizedBox(width: RungicTokens.spaceS),
                  Expanded(
                    child: switch (item.state) {
                      TransferState.running when item.total > 0 => Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Row(
                            children: [
                              Expanded(
                                child: Text(item.outgoing && item.target == PushTarget.install ? '安装 ${item.name}' : item.name,
                                            maxLines: 1, overflow: TextOverflow.ellipsis, style: t.text(RungicTokens.label)),
                              ),
                              Text('${formatBytes(item.done)} / ${formatBytes(item.total)}',
                                   style: t.text(RungicTokens.label, color: c.dim, tabular: true)),
                            ],
                          ),
                          const SizedBox(height: RungicTokens.spaceXs),
                          RProgress(value: item.done / item.total),
                        ],
                      ),
                      TransferState.waiting || TransferState.running =>
                        Text('${item.name}：等待中', maxLines: 1, overflow: TextOverflow.ellipsis, style: t.text(RungicTokens.label, color: c.dim)),
                      _ => Text(
                        item.state == TransferState.done ? '${item.name}：${item.message}' : '${item.name} 没有传完：${item.message}',
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: t.text(RungicTokens.label, color: item.state == TransferState.failed ? c.negative : c.text),
                      ),
                    },
                  ),
                  if ((item.saved, onReveal) case (final File saved, final reveal?)) ...[
                    const SizedBox(width: RungicTokens.spaceS),
                    RPillButton(label: revealLabel, compact: true, onPressed: () => reveal(saved)),
                  ],
                ],
              ),
            ),
          if (finished)
            Align(
              alignment: Alignment.centerRight,
              child: RPillButton(label: '清除', compact: true, onPressed: transfers.clearFinished),
            ),
        ],
      ),
    );
  }
}

/// Over the picture while files are dragged onto it.
class DropHint extends StatelessWidget {
  const DropHint({super.key});

  @override
  Widget build(BuildContext context) {
    final t = RungicTheme.of(context);
    return IgnorePointer(
      child: ColoredBox(
        color: t.colors.scrim,
        child: Center(
          child: Container(
            padding: const EdgeInsets.all(RungicTokens.spaceXxl),
            decoration: BoxDecoration(color: t.colors.background, borderRadius: BorderRadius.circular(RungicTokens.radiusSheet)),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const RIcon('upload', size: RungicTokens.iconHero),
                const SizedBox(height: RungicTokens.spaceS),
                Text('松开放进手机', style: t.text(RungicTokens.title)),
                Text('APK 会安装，其他文件存到“Download”', style: t.text(RungicTokens.label, color: t.colors.dim)),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
