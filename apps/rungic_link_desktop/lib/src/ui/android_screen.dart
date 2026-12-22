/// What the remote desktop adds around Android's screen (docs/124 §7): the keyboard with the
/// Mac's input method, the emulator-style toolbar, the files panel and the transfer bar.
library;

import 'dart:async';
import 'dart:io';

import 'package:charcoal_icons/charcoal_icons.dart';
import 'package:charcoal_ui/admin.dart' show CharcoalMeter;
import 'package:charcoal_ui/charcoal_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../app/android_device.dart';
import '../app/android_keyboard.dart';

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
    super.key,
  });

  final AndroidKeyboard keyboard;
  final ValueChanged<String> onText;
  final ValueChanged<bool>? onFocusChange;
  final bool autofocus;
  final Widget child;

  @override
  State<AndroidInput> createState() => AndroidInputState();
}

class AndroidInputState extends State<AndroidInput> with TextInputClient {
  final focus = FocusNode(debugLabel: 'Android keyboard');
  TextInputConnection? _connection;
  TextEditingValue _value = TextEditingValue.empty;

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
      onPointerDown: (_) => focus.requestFocus(),
      child: widget.child,
    ),
  );
}

/// One toolbar button that presses on pointer down and releases on pointer up, so holding it
/// holds the phone's key. It never takes the keyboard from the picture.
class _HoldButton extends StatefulWidget {
  const _HoldButton({required this.icon, required this.label, this.onDown, this.onUp, this.onTap, this.selected});

  final CharcoalIconData icon;
  final String label;
  final VoidCallback? onDown;
  final VoidCallback? onUp;
  final VoidCallback? onTap;
  final bool? selected;

  @override
  State<_HoldButton> createState() => _HoldButtonState();
}

class _HoldButtonState extends State<_HoldButton> {
  final _focus = FocusNode(skipTraversal: true, canRequestFocus: false);

  /// The key is down on the phone because of a pointer on this button.
  bool _holding = false;

  /// The press came from a pointer (its down and up were sent), not from accessibility.
  bool _byPointer = false;

  @override
  void dispose() {
    _focus.dispose();
    super.dispose();
  }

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
      child: CharcoalIconButton(
        icon: CharcoalIconView(widget.icon),
        semanticLabel: widget.label,
        focusNode: _focus,
        selected: widget.selected,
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

/// The emulator's side bar: power, volume, rotate, back, home, recents, menu, then files.
class AndroidToolbar extends StatelessWidget {
  const AndroidToolbar({required this.device, required this.onRotate, required this.onFiles, required this.filesOpen, super.key});

  final AndroidDevice device;
  final VoidCallback onRotate;
  final VoidCallback onFiles;
  final bool filesOpen;

  Widget _key(AndroidKey key, CharcoalIconData icon) => _HoldButton(
    icon: icon,
    label: '${key.label}（${shortcutLabels[key]}）',
    onDown: () => device.key(key, down: true),
    onUp: () => device.key(key, down: false),
  );

  @override
  Widget build(BuildContext context) => CharcoalPadding(
    padding: const CharcoalInset.symmetric(horizontal: CharcoalSpace.xs, vertical: CharcoalSpace.sm),
    child: Column(
      children: [
        _key(AndroidKey.power, CharcoalIcons.lock),
        _key(AndroidKey.volumeUp, CharcoalIcons.add),
        _key(AndroidKey.volumeDown, CharcoalIcons.subtract),
        _HoldButton(icon: CharcoalIcons.deviceRotate, label: '旋转（${shortcutLabels[AndroidCommand.rotate]}）', onTap: onRotate),
        const CharcoalGap(CharcoalSpace.md),
        _key(AndroidKey.back, CharcoalIcons.arrowLeft),
        _key(AndroidKey.home, CharcoalIcons.home),
        _key(AndroidKey.recents, CharcoalIcons.squares2x2),
        _key(AndroidKey.menu, CharcoalIcons.dotsVertical),
        const Spacer(),
        _HoldButton(icon: CharcoalIcons.folder, label: '手机上的文件', onTap: onFiles, selected: filesOpen),
      ],
    ),
  );
}

/// Browses the phone's shared storage from `/sdcard` down; a file is saved to this computer's
/// Downloads with 存到 Mac.
class FilesPanel extends StatefulWidget {
  const FilesPanel({required this.device, required this.transfers, required this.onClose, super.key});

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
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        CharcoalPadding(
          padding: const CharcoalInset.symmetric(horizontal: CharcoalSpace.sm, vertical: CharcoalSpace.xs),
          child: Row(
            children: [
              CharcoalIconButton(
                icon: const CharcoalIconView(CharcoalIcons.chevronLeft),
                semanticLabel: '上一层',
                onPressed: parts.isEmpty ? null : () => _open(parts.sublist(0, parts.length - 1).join('/')),
              ),
              const CharcoalGap(CharcoalSpace.xs),
              Expanded(
                child: CharcoalText(
                  parts.isEmpty ? '内部存储' : '内部存储 / ${parts.join(' / ')}',
                  role: CharcoalTextRole.sectionTitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              CharcoalIconButton(
                icon: const CharcoalIconView(CharcoalIcons.x),
                semanticLabel: '关闭文件面板',
                onPressed: widget.onClose,
              ),
            ],
          ),
        ),
        Expanded(
          child: switch ((_loading, _problem, listing)) {
            (true, _, _) => const CharcoalLoadingState(semanticLabel: '正在列出手机上的文件'),
            (_, final String problem, _) => CharcoalErrorState(message: '没有列出文件：$problem', onRetry: () => _open(_path)),
            (_, _, final AndroidListing l) when l.entries.isEmpty =>
              const CharcoalEmptyState(icon: CharcoalIcons.folderOpen, message: '这个文件夹是空的'),
            (_, _, final AndroidListing l) => SingleChildScrollView(
              child: CharcoalList(
                children: [
                  for (final entry in l.entries)
                    CharcoalListRow(
                      title: entry.name,
                      leading: CharcoalIconView(entry.dir ? CharcoalIcons.folder : CharcoalIcons.file),
                      subtitle: entry.dir ? null : formatBytes(entry.size),
                      showChevron: entry.dir,
                      onPressed: entry.dir ? () => _open(_join(entry.name)) : null,
                      trailing: [
                        if (!entry.dir)
                          CharcoalIconButton(
                            icon: const CharcoalIconView(CharcoalIcons.download),
                            semanticLabel: '存到 Mac：${entry.name}',
                            onPressed: () => widget.transfers.pull(_join(entry.name)),
                          ),
                      ],
                    ),
                  if (l.truncated) const CharcoalListRow(title: '只列出了前 2000 项', showChevron: false),
                ],
              ),
            ),
            _ => const SizedBox.shrink(),
          },
        ),
      ],
    );
  }
}

/// Files on their way, one row each: name, bytes so far, then where they went or why not.
class TransferBar extends StatelessWidget {
  const TransferBar({required this.transfers, required this.onReveal, super.key});

  final Transfers transfers;
  final ValueChanged<File> onReveal;

  @override
  Widget build(BuildContext context) {
    final items = transfers.items;
    final finished = items.every((t) => t.state == TransferState.done || t.state == TransferState.failed);
    return CharcoalPadding(
      padding: const CharcoalInset.symmetric(horizontal: CharcoalSpace.md, vertical: CharcoalSpace.xs),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final t in items.length > 4 ? items.sublist(items.length - 4) : items)
            Row(
              children: [
                CharcoalIconView(switch (t.state) {
                  TransferState.done => CharcoalIcons.check,
                  TransferState.failed => CharcoalIcons.warnTriangle,
                  _ => t.outgoing ? CharcoalIcons.upload : CharcoalIcons.download,
                }),
                const CharcoalGap(CharcoalSpace.xs),
                Expanded(
                  child: switch (t.state) {
                    TransferState.running when t.total > 0 => CharcoalMeter(
                      label: t.outgoing && t.target == PushTarget.install ? '安装 ${t.name}' : t.name,
                      value: '${formatBytes(t.done)} / ${formatBytes(t.total)}',
                      fraction: t.done / t.total,
                    ),
                    TransferState.waiting || TransferState.running =>
                      CharcoalText('${t.name}：等待中', role: CharcoalTextRole.caption, maxLines: 1),
                    _ => CharcoalText(
                      t.state == TransferState.done ? '${t.name}：${t.message}' : '${t.name} 没有传完：${t.message}',
                      role: CharcoalTextRole.caption,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                  },
                ),
                if (t.saved case final File saved)
                  CharcoalButton(onPressed: () => onReveal(saved), child: const Text('在 Finder 中显示')),
              ],
            ),
          if (finished)
            Align(
              alignment: Alignment.centerRight,
              child: CharcoalButton(onPressed: transfers.clearFinished, child: const Text('清除')),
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
  Widget build(BuildContext context) => IgnorePointer(
    child: ColoredBox(
      color: CharcoalTheme.of(context).colors.scrim,
      child: const Center(
        child: CharcoalCard(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              CharcoalIconView(CharcoalIcons.upload),
              CharcoalGap(CharcoalSpace.sm),
              CharcoalText('松开放进手机', role: CharcoalTextRole.sectionTitle),
              CharcoalText('APK 会安装，其他文件存到“Download”', role: CharcoalTextRole.caption),
            ],
          ),
        ),
      ),
    ),
  );
}
