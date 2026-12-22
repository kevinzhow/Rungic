/// What the SMS list reads out of a conversation (Kevin, 2026-12-22: “你自己想想这个界面怎么设计才
/// 符合直觉”): who sent it, the preview without the signature already shown as the title, a compact
/// time, a short SIM label and the verification code to copy. Pure functions, no Flutter.
library;

/// Who a conversation is with, as the list shows it: [title] first, [number] (formatted) as the
/// secondary line when the title is not the number, and [preview] of [text] without the 【brand】
/// already shown as the title.
class SmsSender {
  const SmsSender({required this.title, required this.number, required this.preview, this.brand});

  final String title;

  /// The address, formatted ([formatPhone]).
  final String number;

  /// The latest message for line 2: without its 【brand】 when the brand is the title.
  final String preview;

  /// The signature the title came from, if it did.
  final String? brand;

  /// Whether [title] is something other than the number (the number then goes under it).
  bool get named => title != number;

  /// One line for where there is room for only one: 「华为：验证码：175343…」.
  String get line => preview.isEmpty ? title : '$title：$preview';
}

/// The carriers' own service numbers (10086, 10086900 …): their 【…】 is a topic (【余额查询】),
/// not a sender, so they are named by the carrier.
const _carrierNumbers = {'10086': '中国移动', '10010': '中国联通', '10000': '中国电信', '10099': '中国广电'};

/// [address]'s sender for the list: [contact] (a name the phone has for it) when given; a carrier's
/// own number by the carrier; else the 【brand】 signing [incomingText] (the latest message *from*
/// them: a reply of mine has no signature); else the full number, formatted. [latestText] is what
/// line 2 previews.
SmsSender smsSender({required String address, required String latestText, String? incomingText, String? contact}) {
  final number = formatPhone(address);
  final name = contact?.trim() ?? '';
  if (name.isNotEmpty) return SmsSender(title: name, number: number, preview: _oneLine(latestText));
  final digits = _digits(address);
  final signed = incomingText == null ? null : smsSignature(incomingText);
  // The preview drops the signature only when the latest message is the one that carries it.
  final unsigned = signed != null && incomingText == latestText ? signed.rest : latestText;
  for (final MapEntry(key: prefix, value: carrier) in _carrierNumbers.entries) {
    if (digits.startsWith(prefix) && digits.length <= 8) {
      // 【中国移动】 under 中国移动 says nothing new; 【余额查询】 does.
      final preview = signed?.brand == carrier ? unsigned : latestText;
      return SmsSender(title: carrier, number: number, preview: _oneLine(preview));
    }
  }
  if (signed != null) return SmsSender(title: signed.brand, number: number, preview: _oneLine(unsigned), brand: signed.brand);
  return SmsSender(title: number, number: number, preview: _oneLine(latestText));
}

/// The brand a service SMS signs with: 【华为】 at the start (or, failing that, at the end), in
/// 【】, 〖〗, full-width ［］ or ASCII []. Null without one, for an empty or unclosed bracket, or a
/// “brand” too long or spread over lines to be a name.
String? smsBrand(String text) => smsSignature(text)?.brand;

/// [smsBrand] and the text without it.
({String brand, String rest})? smsSignature(String text) {
  final trimmed = text.trim();
  for (final pattern in [_leading, _trailing]) {
    final m = pattern.firstMatch(trimmed);
    if (m == null) continue;
    final brand = m.group(1)!.trim();
    if (brand.isEmpty || brand.runes.length > _brandMax || brand.contains('\n')) continue;
    final rest = trimmed.replaceRange(m.start, m.end, '').trim();
    return (brand: brand, rest: rest);
  }
  return null;
}

const _open = r'【〖［\[';
const _close = r'】〗］\]';
const _brandMax = 16;

/// One or more opening brackets (【【华为】】 is still 华为), the name, the closing ones.
final _leading = RegExp('^[$_open]+([^$_open$_close]+)[$_close]+');
final _trailing = RegExp('[$_open]+([^$_open$_close]+)[$_close]+\$');

/// A phone number as people write it: +86 138 0013 8000, 138 0013 8000. Service numbers (10086,
/// 106…) and anything else stay as they are, whole.
String formatPhone(String address) {
  final a = address.trim();
  final compact = a.replaceAll(RegExp(r'[\s\-]'), '');
  final cn = RegExp(r'^(\+?86)?(1[3-9]\d{9})$').firstMatch(compact);
  if (cn == null) return a;
  final n = cn.group(2)!;
  final local = '${n.substring(0, 3)} ${n.substring(3, 7)} ${n.substring(7)}';
  return cn.group(1) == null ? local : '+86 $local';
}

/// A service number (10086, 106…, 95…): what signs its texts with a 【brand】. A mobile number
/// (formatPhone formats it) is a person's.
bool isServiceNumber(String address) => formatPhone(address) == address.trim() && _digits(address).isNotEmpty;

/// The same number written two ways (+86 138…, 138…; spaces, dashes).
bool sameNumber(String a, String b) => _digits(a) == _digits(b);

String _digits(String address) {
  final d = address.replaceAll(RegExp(r'\D'), '');
  return address.trim().startsWith('+86') && d.startsWith('86') ? d.substring(2) : d;
}

String _oneLine(String text) => text.replaceAll(RegExp(r'\s*\n\s*'), ' ').trim();

const _weekdays = ['周一', '周二', '周三', '周四', '周五', '周六', '周日'];

/// The list's compact time of [date] as seen at [now]: today 23:29; yesterday 昨天; within the last
/// week the weekday (周日); this year 12/20; before it 2025/12/20. A date ahead of [now] (the
/// phone's clock) counts as today when it is the same day, else by its date.
String smsWhen(DateTime date, DateTime now) {
  String two(int v) => v.toString().padLeft(2, '0');
  final days = DateTime.utc(now.year, now.month, now.day).difference(DateTime.utc(date.year, date.month, date.day)).inDays;
  if (days == 0) return '${two(date.hour)}:${two(date.minute)}';
  if (days == 1) return '昨天';
  if (days > 1 && days < 7) return _weekdays[date.weekday - 1];
  if (date.year == now.year) return '${date.month}/${date.day}';
  return '${date.year}/${date.month}/${date.day}';
}

/// A SIM's name as a short tag: the carrier (中国移动 → 移动, China Unicom → 联通), else the name
/// itself, at most four characters.
String simTag(String label) {
  final l = label.trim();
  final lower = l.toLowerCase();
  if (l.contains('移动') || lower.contains('mobile') || lower.contains('cmcc')) return '移动';
  if (l.contains('电信') || lower.contains('telecom') || lower.contains('ctcc')) return '电信';
  if (l.contains('联通') || lower.contains('unicom') || lower.contains('cucc')) return '联通';
  if (l.contains('广电') || lower.contains('cbn')) return '广电';
  final runes = l.runes.toList();
  return runes.length <= 4 ? l : String.fromCharCodes(runes.take(4));
}

/// The words a code sits next to. Longest first, so 动态密码 wins over 密码-less matches.
const _codeWords = [
  '验证码', '校验码', '动态码', '动态密码', '认证码', '确认码', '安全码', '授权码', '激活码', '登录码', '短信码',
  'verification code', 'security code', 'passcode', 'one-time code', 'otp', 'code',
];

/// A 4–8 letter-or-digit token with at least one digit, not glued to more letters, digits or a mask.
final _token = RegExp(r'(?<![A-Za-z0-9*])(?=[A-Za-z]*\d)[A-Za-z0-9]{4,8}(?![A-Za-z0-9*])');

/// What may stand between the word and the code: no digit, no sentence break, a few characters
/// (验证码为：, code is; before the word a little more: “是您的华为”, “is your Google”). A comma or
/// a full stop ends the clause the code belongs to.
final _gapAfter = RegExp(r'^[^0-9。！？；;!?，,\n]{0,8}$');
final _gapBefore = RegExp(r'^[^0-9。！？；;!?，,\n]{0,16}$');

/// A token followed by these is a quantity, a date or a time, not a code.
final _unitAfter = RegExp(r'^\s*([元块角分秒%％年月日时号点:：/\-]|\.\d|分钟|小时|天|个)');

/// A token after these is money or part of a number (G-123456 is a code: the dash may stay).
final _before = RegExp(r'[¥￥$./]$');

/// The verification code in [text]: a 4–8 digit or letter-and-digit code next to 验证码, 校验码,
/// 动态码, 认证码, code … (after the word first, as 验证码：175343; else before it, as “175343 是您的
/// 验证码”). Null when there is no such word, or nothing next to it looks like a code.
String? verificationCode(String text) {
  final lower = text.toLowerCase();
  final words = <(int, int)>[];
  for (final word in _codeWords) {
    for (var at = lower.indexOf(word); at >= 0; at = lower.indexOf(word, at + 1)) {
      final end = at + word.length;
      final ascii = RegExp(r'^[a-z]').hasMatch(word);
      // English words stand alone (not “barcode”, “codes”); a longer word already found covers this one.
      if (ascii && ((at > 0 && RegExp(r'[a-z]').hasMatch(lower[at - 1])) || (end < lower.length && RegExp(r'[a-z]').hasMatch(lower[end])))) {
        continue;
      }
      if (words.any((w) => at >= w.$1 && end <= w.$2)) continue;
      words.add((at, end));
    }
  }
  words.sort((a, b) => a.$1.compareTo(b.$1));
  bool quantity(RegExpMatch m) =>
      _unitAfter.hasMatch(text.substring(m.end)) || _before.hasMatch(text.substring(0, m.start).trimRight());
  for (final (_, end) in words) {
    // After the word: the first token, if only a short gap lies between.
    final after = _token.allMatches(text, end).firstOrNull;
    if (after != null && _gapAfter.hasMatch(text.substring(end, after.start)) && !quantity(after)) return after.group(0);
  }
  for (final (start, _) in words) {
    // Before it: the last token ahead of the word, the same gap.
    final before = _token.allMatches(text.substring(0, start)).lastOrNull;
    if (before != null && _gapBefore.hasMatch(text.substring(before.end, start)) && !quantity(before)) return before.group(0);
  }
  return null;
}
