/// A text field in SecretField.qml's look (Rungic has no plain field of its own): 52 px on the
/// fill, radiusInput, a 1.5 px edge that is strong while focused and negative on error, callout
/// text, dim placeholder. States: normal, focused, error, disabled.
library;

import 'package:flutter/material.dart'
    show InputDecoration, InputDecorationTheme, Material, MaterialType, TextField, Theme;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../rungic_theme.dart';

enum RFieldState { normal, focused, error, disabled }

class RField extends StatefulWidget {
  const RField({
    this.controller,
    this.placeholder,
    this.label,
    this.error = false,
    this.enabled = true,
    this.mono = false,
    this.large = false,
    this.keyboardType,
    this.inputFormatters,
    this.onChanged,
    this.onSubmitted,
    this.focusNode,
    this.autofocus = false,
    this.trailing,
    this.forced,
    this.maxLines = 1,
    this.textInputAction,
    this.bar = false,
    super.key,
  });

  final TextEditingController? controller;
  final String? placeholder;

  /// For screen readers (the field shows only its placeholder).
  final String? label;
  final bool error;
  final bool enabled;
  final bool mono;

  /// Link: the dial pad's number, in heroSize.
  final bool large;
  final TextInputType? keyboardType;
  final List<TextInputFormatter>? inputFormatters;
  final ValueChanged<String>? onChanged;
  final ValueChanged<String>? onSubmitted;
  final FocusNode? focusNode;
  final bool autofocus;
  final Widget? trailing;
  final RFieldState? forced;
  final int? maxLines;
  final TextInputAction? textInputAction;

  /// TextBar.qml's look: the composer's bar (field high, fully round, the send button inside at
  /// inset).
  final bool bar;

  @override
  State<RField> createState() => _RFieldState();
}

class _RFieldState extends State<RField> {
  late final FocusNode _focus = widget.focusNode ?? FocusNode(debugLabel: widget.label);

  @override
  void initState() {
    super.initState();
    _focus.addListener(_changed);
  }

  void _changed() => setState(() {});

  @override
  void dispose() {
    _focus.removeListener(_changed);
    if (widget.focusNode == null) _focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = RungicTheme.of(context);
    final c = t.colors;
    final state =
        widget.forced ??
        (!widget.enabled
            ? RFieldState.disabled
            : widget.error
            ? RFieldState.error
            : _focus.hasFocus
            ? RFieldState.focused
            : RFieldState.normal);
    final type = widget.large ? RungicTokens.hero : RungicTokens.callout;
    final style = t.text(
      type,
      color: state == RFieldState.disabled ? c.dim : c.text,
      mono: widget.mono,
      weight: RungicTokens.weightRegular,
      tabular: widget.large,
    );
    final bar = widget.bar;
    return AnimatedContainer(
      duration: RungicTokens.quick,
      constraints: BoxConstraints(minHeight: widget.large || bar ? RungicTokens.field : RungicTokens.controlL),
      padding: EdgeInsets.only(
        left: bar ? RungicTokens.spaceXl : RungicTokens.spaceL,
        right: widget.trailing == null ? RungicTokens.spaceL : (bar ? RungicTokens.inset : RungicTokens.spaceXs),
        top: bar ? RungicTokens.inset : 0,
        bottom: bar ? RungicTokens.inset : 0,
      ),
      decoration: BoxDecoration(
        color: c.fill,
        borderRadius: BorderRadius.circular(bar ? RungicTokens.radiusField : RungicTokens.radiusInput),
        border: Border.all(
          width: RungicTokens.fieldBorder,
          color: switch (state) {
            RFieldState.focused => c.strong,
            RFieldState.error => c.negative,
            _ => rungicClear(c.strong),
          },
        ),
      ),
      child: Row(
        children: [
          Expanded(
            // Charcoal's input theme (padding, a minimum height) would sit the text high in the
            // field; the field draws its own box, so the editor gets no decoration theme at all.
            child: Theme(
              data: Theme.of(context).copyWith(inputDecorationTheme: const InputDecorationTheme()),
              child: Material(
                type: MaterialType.transparency,
                child: Semantics(
                  label: widget.label,
                  child: TextField(
                    controller: widget.controller,
                    focusNode: _focus,
                    autofocus: widget.autofocus,
                    enabled: widget.enabled,
                    style: style,
                    cursorColor: c.text,
                    cursorWidth: RungicTokens.focusWidth,
                    maxLines: widget.maxLines,
                    minLines: 1,
                    textAlignVertical: TextAlignVertical.center,
                    keyboardType: widget.keyboardType,
                    inputFormatters: widget.inputFormatters,
                    textInputAction: widget.textInputAction,
                    onChanged: widget.onChanged,
                    onSubmitted: widget.onSubmitted,
                    decoration: InputDecoration.collapsed(
                      hintText: widget.placeholder,
                      hintStyle: style.copyWith(color: c.dim),
                    ),
                  ),
                ),
              ),
            ),
          ),
          ?widget.trailing,
        ],
      ),
    );
  }
}
