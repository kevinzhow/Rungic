import 'native.dart';

/// 网关模式's words (design §2.2, §2.3): 网关模式, 网关连接, 登记, 配对连接, 授权方式, 本机服务, 网关.

/// The gateway's host in a sentence: the host's own name ("host-a", hello's or info's), else the
/// registered address, else 网关主机 (a 登记 that failed before the gateway said who it is). Never
/// the name the gateway goes by in Rungic Link: since 登记 that is the phone's own (bug 2).
String gatewayHost(GatewayStatus g) => g.host ?? g.registration.host ?? switch (g.address) {
  final a? => hostOnly(a),
  null => '网关主机',
};

/// 'wifi' / 'usb' as the pages say it.
String viaWord(String? via) => via == 'usb' ? '数据线' : 'Wi-Fi';

/// "经 Wi-Fi", "经数据线".
String viaPhrase(String? via) => via == 'usb' ? '经数据线' : '经 Wi-Fi';

/// The full sentence for the address page and 登记 (design §2.3's right column).
String problemText(GatewayProblem p, GatewayStatus g, {String? typedHost}) {
  final gw = gatewayHost(g);
  final host = p.host ?? typedHost ?? g.address ?? '这个地址';
  return switch (p.code) {
    'no_answer' => '等了 10 秒，$host 没回应：手机现在的网络到不了这个地址。手机要和 $gw 在同一个局域网里，或者插在 $gw 上。',
    'name_not_found' => '这台手机找不到 $host 这个名字：检查有没有写错，或者填 $gw 的局域网地址，比如 192.0.2.5。',
    'refused' => '$host 到得了，但端口 ${p.port ?? 47390} 上没有程序：在 $gw 上运行 rungic-gateway status 看网关开没开。',
    'not_phone_gateway' => '$host:${p.port ?? 47390} 上不是能收手机的 Rungic 网关：要填装了 rungic-gateway 的 Linux 主机。',
    'not_pairing' => '$gw 现在没在等手机登记：在 $gw 上运行 rungic-gateway pair-phone，再点「连接」。',
    'declined' => '没登记：两边数字不一样，说明连到的不是 $gw，或者中间有东西改了连接。检查地址后再试。',
    'has_phone' => '$gw 上的网关已经登记了「${p.phone ?? '另一台手机'}」，一个网关只接一台手机。在 $gw 上先运行 rungic-gateway forget-phone，'
        '或者给这台手机另装一个网关（install --port 47391），这里填 ${hostOnly(host)}:47391。',
    'busy' => '$gw 上的网关正忙：另一台手机正在登记，或者这里失败太多次了。等 10 分钟再试。',
    'mismatch' => '这个地址上的网关不是登记过的 $gw：身份对不上。$gw 重装过网关就点「重新登记」，不清楚就先别连。',
    'not_recognized' => '$gw 不认这台手机了（在 $gw 上移除过）：要用就重新登记。',
    'no_network' => '手机现在没有网络：连上 Wi-Fi 或插在 $gw 上，就会自己连。',
    'lost' => '和 $gw 的网关连接断了。',
    'invalid_address' => '这不是地址：填 IP 或名字，可以带 :端口，比如 192.0.2.5 或 192.0.2.5:47391。',
    _ => '没连上：${p.message ?? p.code}',
  };
}

/// The short reason under the 网关 row while it retries (design PNG 1, third phone).
String problemShort(GatewayProblem p, GatewayStatus g) {
  final gw = gatewayHost(g);
  return switch (p.code) {
    'no_answer' => '等了 10 秒没回应：手机现在的网络到不了这个地址',
    'name_not_found' => '这台手机找不到 ${p.host ?? '这个名字'}',
    'refused' => '到得了，但端口 ${p.port ?? 47390} 上没有程序：网关没开',
    'not_phone_gateway' => '这个地址上不是能收手机的 Rungic 网关',
    'no_network' => '手机现在没有网络',
    'not_recognized' => '$gw 不认这台手机了：要用就重新登记',
    'mismatch' => '身份对不上：这个地址上的网关不是登记过的 $gw',
    'lost' => '连接断了',
    _ => p.message ?? p.code,
  };
}

/// "192.0.2.5" from "192.0.2.5:47390" (an IPv6 address keeps its brackets).
String hostOnly(String address) {
  if (address.startsWith('[')) return address.substring(0, address.indexOf(']') + 1);
  final colon = address.lastIndexOf(':');
  return colon > 0 && address.indexOf(':') == colon ? address.substring(0, colon) : address;
}

/// "4 分钟", "1 小时 5 分钟", "不到 1 分钟".
String lasted(DateTime since, DateTime now) {
  final d = now.difference(since);
  if (d.inMinutes < 1) return '不到 1 分钟';
  if (d.inHours < 1) return '${d.inMinutes} 分钟';
  final minutes = d.inMinutes % 60;
  return '${d.inHours} 小时${minutes == 0 ? '' : ' $minutes 分钟'}';
}
