// Shift Left for the design system (docs/123 “界面：Rungic 设计系统”): the pages in lib/src/ui take
// colours, type sizes and spaces from Rungic's tokens (lib/src/ui/rungic_theme.dart) and its
// components (lib/src/ui/rungic/), never from literals of their own.
//
// - Color(0x…) and Colors.… only in the theme file.
// - A numeric fontSize, or EdgeInsets / SizedBox with a numeric literal (0 aside), only in the
//   theme file and the components.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

const _theme = 'lib/src/ui/rungic_theme.dart';
const _components = 'lib/src/ui/rungic/';

/// Every finding in [source]: (line, what).
List<(int, String)> literalFindings(String source, {required bool colorsAllowed, required bool sizesAllowed}) {
  final code = _stripComments(source);
  final found = <(int, String)>[];
  int lineOf(int offset) => '\n'.allMatches(code.substring(0, offset)).length + 1;
  if (!colorsAllowed) {
    for (final m in RegExp(r'\bColor\s*\(\s*0x|\bColors\.\w+|\bColor\.fromA?RGBO?\s*\(').allMatches(code)) {
      found.add((lineOf(m.start), 'colour literal ${m.group(0)}'));
    }
  }
  if (!sizesAllowed) {
    for (final m in RegExp(r'\bfontSize\s*:\s*-?\d').allMatches(code)) {
      found.add((lineOf(m.start), 'numeric fontSize'));
    }
    for (final m in RegExp(r'\b(EdgeInsets|EdgeInsetsDirectional|SizedBox)(\.\w+)?\s*\(').allMatches(code)) {
      final args = _argsFrom(code, m.end - 1);
      final number = RegExp(r'(?<![\w.$])(\d+\.\d+|\d+)(?![\w.])').allMatches(args).map((n) => n.group(0)!).where((n) => double.parse(n) != 0);
      if (number.isNotEmpty) found.add((lineOf(m.start), '${m.group(1)}${m.group(2) ?? ''} with ${number.first}'));
    }
  }
  return found;
}

/// The text between the parenthesis at [open] and its match.
String _argsFrom(String code, int open) {
  var depth = 0;
  for (var i = open; i < code.length; i++) {
    if (code[i] == '(') depth++;
    if (code[i] == ')' && --depth == 0) return code.substring(open + 1, i);
  }
  return code.substring(open + 1);
}

/// Comments blanked (newlines kept, so line numbers stay); strings stay (a literal in a string is
/// not a widget's literal, but none of the patterns occur in Link's strings).
String _stripComments(String source) => source
    .replaceAllMapped(RegExp(r'/\*.*?\*/', dotAll: true), (m) => m.group(0)!.replaceAll(RegExp(r'[^\n]'), ' '))
    .replaceAllMapped(RegExp(r'//[^\n]*'), (m) => ' ' * m.group(0)!.length);

void main() {
  // covers: desktop.rungic-link-mac/E8
  test('pages in lib/src/ui use Rungic tokens, not literal colours, type sizes or spaces', () {
    final problems = <String>[];
    final files = Directory('lib/src/ui').listSync(recursive: true).whereType<File>().where((f) => f.path.endsWith('.dart'));
    expect(files, isNotEmpty);
    for (final file in files) {
      final path = file.path.replaceAll(r'\', '/');
      final theme = path.endsWith(_theme);
      final component = path.contains(_components);
      for (final (line, what) in literalFindings(file.readAsStringSync(), colorsAllowed: theme, sizesAllowed: theme || component)) {
        problems.add('$path:$line: $what');
      }
    }
    expect(problems, isEmpty, reason: 'take the value from RungicTokens (lib/src/ui/rungic_theme.dart):\n${problems.join('\n')}');
  });

  // covers: desktop.rungic-link-mac/E8
  test('the check finds what it is for', () {
    List<String> find(String code, {bool colors = false, bool sizes = false}) =>
        [for (final (_, what) in literalFindings(code, colorsAllowed: colors, sizesAllowed: sizes)) what];
    expect(find('final c = Color(0xFF28AA4B);'), ['colour literal Color(0x']);
    expect(find('color: Colors.green,'), ['colour literal Colors.green']);
    expect(find("TextStyle(fontSize: 14)"), ['numeric fontSize']);
    expect(find('padding: const EdgeInsets.all(16),'), ['EdgeInsets.all with 16']);
    expect(find('EdgeInsets.fromLTRB(\n  RungicTokens.gutter, 0, 12.5, 0)'), ['EdgeInsets.fromLTRB with 12.5']);
    expect(find('const SizedBox(height: 8)'), ['SizedBox with 8']);
    expect(find('SizedBox.square(dimension: 20)'), ['SizedBox.square with 20']);
    // Tokens, zero and comments pass; the theme may hold colours, components may hold sizes.
    expect(find('const SizedBox(height: RungicTokens.spaceS)'), isEmpty);
    expect(find('EdgeInsets.fromLTRB(RungicTokens.gutter, 0, RungicTokens.gutter, 0)'), isEmpty);
    expect(find('SizedBox(width: RungicTokens.spaceXs + RungicTokens.spaceXxs)'), isEmpty);
    expect(find('// was Color(0xFF28AA4B) and EdgeInsets.all(16)'), isEmpty);
    expect(find('const c = Color(0xFF232629);', colors: true), isEmpty);
    expect(find('SizedBox(height: 8)', sizes: true), isEmpty);
  });
}
