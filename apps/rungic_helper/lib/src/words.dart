import 'native.dart';

/// The name the helper pairs under in 「已配对的设备」 (strings.xml device_name): no space, the
/// X70's list cuts a name at a space.
const pairedName = 'Rungic助手';

/// 启动方式 (terms.txt).
String startModeLabel(StartMode mode) => switch (mode) {
  StartMode.auto => '自动（有线优先）',
  StartMode.wired => '只用有线授权',
  StartMode.wireless => '只用无线授权',
};

/// The wired host to name ("插回 host-a"): the one that started the 本机服务 last, else one that
/// registered (as HelperService's notifications name it, GrantSettings.hostName). Null when no
/// host ever called the helper.
String? knownHost(HelperStatus s) => s.startedByHost ?? (s.hosts.isEmpty ? null : s.hosts.first);

/// A host's name inside a Chinese sentence: spaced when there is one, else 「主机」.
String hostWord(HelperStatus s) => switch (knownHost(s)) {
  final host? => ' $host ',
  null => '主机',
};

/// "10:41" today, "12月22日 10:41" another day.
String clock(DateTime at, DateTime now) {
  String two(int n) => n.toString().padLeft(2, '0');
  final hm = '${two(at.hour)}:${two(at.minute)}';
  final today = at.year == now.year && at.month == now.month && at.day == now.day;
  return today ? hm : '${at.month}月${at.day}日 $hm';
}

/// Whether the 本机服务 run and were started by 有线授权 / 无线授权.
bool runningWired(HelperStatus s) => s.running && s.startedBy == 'wired';
bool runningWireless(HelperStatus s) => s.running && s.startedBy == 'wireless';

/// The user pressed 停止 and nothing is under way: the services stay stopped until 启动 here.
bool stoppedHere(HelperStatus s) =>
    s.phase == LinkPhase.stoppedByUser ||
    (s.stoppedByUser && const {LinkPhase.off, LinkPhase.waitingWifi, LinkPhase.waitingWired, LinkPhase.paused}.contains(s.phase));

/// Neither 授权方式 can start the 本机服务 now (37e): not plugged into a host, and 无线授权 waits
/// for Wi-Fi or for this Wi-Fi to be allowed.
bool neitherAvailable(HelperStatus s) =>
    !s.pluggedIntoHost && !stoppedHere(s) && (s.phase == LinkPhase.paused || s.phase == LinkPhase.waitingWifi);

/// Whether 「启动」 can do something: HelperService.startLink ends 停止 always; otherwise it starts
/// the services itself only when paired and the 启动方式 lets 无线授权 start them.
bool startCanHelp(HelperStatus s) {
  if (stoppedHere(s)) return true;
  return s.paired && s.startMode != StartMode.wired && s.servicesBundled;
}
