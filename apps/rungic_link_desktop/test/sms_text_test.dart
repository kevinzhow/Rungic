// What the SMS list reads out of a conversation (lib/src/app/sms_text.dart): the sender, the
// compact time, the SIM tag and the verification code. Samples from Kevin's list (2026-12-22, e.png).

import 'package:flutter_test/flutter_test.dart';
import 'package:rungic_link_desktop/src/app/sms_text.dart';

void main() {
  group('brand', () {
    // covers: desktop.rungic-link-mac/E8
    test('a leading 【…】 in Chinese, 〖〗, full-width and ASCII brackets', () {
      expect(smsBrand('【华为】验证码：175343，用于华为账号登录'), '华为');
      expect(smsBrand('【妙见岛】您的验证码为：4575，请勿泄露于他人'), '妙见岛');
      expect(smsBrand('  【OPPO】验证码：519912'), 'OPPO');
      expect(smsBrand('〖小米〗您的验证码：934958'), '小米');
      expect(smsBrand('［中国银行］您的账户…'), '中国银行');
      expect(smsBrand('[vivo] 开放平台短信验证码：851673'), 'vivo');
      expect(smsBrand('【 荣耀 】尊敬的开发者'), '荣耀');
    });

    // covers: desktop.rungic-link-mac/E8
    test('a trailing one when there is none at the start', () {
      expect(smsBrand('您的验证码是 4321，5 分钟内有效。【京东】'), '京东');
      expect(smsBrand('您的快件已到达丰巢柜。[顺丰速运]  '), '顺丰速运');
      expect(smsBrand('【招商银行】您的账户变动【请核实】'), '招商银行', reason: 'the leading one wins');
    });

    // covers: desktop.rungic-link-mac/E8
    test('nested, odd and missing brackets', () {
      expect(smsBrand('【【华为】】验证码'), '华为');
      expect(smsBrand('【】验证码 1234'), isNull);
      expect(smsBrand('【华为验证码：175343'), isNull, reason: 'never closed');
      expect(smsBrand('华为】验证码：175343'), isNull, reason: 'never opened');
      expect(smsBrand('【这是一个远远超过十六个字的并不是品牌名称的东西】正文'), isNull);
      expect(smsBrand('【华\n为】验证码'), isNull);
      expect(smsBrand('好的，晚上七点楼下见。'), isNull);
      expect(smsBrand('他说【对】然后走了'), isNull, reason: 'in the middle: not a signature');
      expect(smsBrand(''), isNull);
    });
  });

  group('sender', () {
    // covers: desktop.rungic-link-mac/E8
    test('a contact, the carrier, the brand, the number: in that order', () {
      const huawei = '【华为】验证码：175343，用于华为账号登录。';
      var s = smsSender(address: '1069384151234', latestText: huawei, incomingText: huawei, contact: '华为客服');
      expect((s.title, s.preview, s.named), ('华为客服', huawei, true));

      s = smsSender(address: '1069384151234', latestText: huawei, incomingText: huawei);
      expect((s.title, s.number, s.preview, s.brand), ('华为', '1069384151234', '验证码：175343，用于华为账号登录。', '华为'));

      const balance = '【余额查询】尊敬的客户，您的余额为 56.20 元。';
      s = smsSender(address: '10086', latestText: balance, incomingText: balance);
      expect((s.title, s.preview), ('中国移动', balance), reason: "a carrier's 【…】 is a topic, kept in the preview");
      expect(smsSender(address: '10086900', latestText: 'x', incomingText: 'x').title, '中国移动');
      const usage = '【中国移动】您本月套餐内通用流量已使用 80%。';
      expect(smsSender(address: '10086', latestText: usage, incomingText: usage).preview, '您本月套餐内通用流量已使用 80%。',
             reason: 'the carrier signing as itself: no need to say it twice');
      expect(smsSender(address: '10010', latestText: 'x').title, '中国联通');

      s = smsSender(address: '+8613800138000', latestText: '好的，晚上七点楼下见。');
      expect((s.title, s.named), ('+86 138 0013 8000', false));
      expect(smsSender(address: '1068479720001', latestText: '没有签名').title, '1068479720001', reason: 'whole, never cut');
    });

    // covers: desktop.rungic-link-mac/E8
    test('my reply is the latest: the brand from theirs, my text as the preview', () {
      final s = smsSender(address: '1069384151234', latestText: 'TD', incomingText: '【华为】验证码：175343');
      expect((s.title, s.preview), ('华为', 'TD'));
      expect(smsSender(address: '1069384151234', latestText: 'TD').title, '1069384151234', reason: 'none of theirs at hand');
    });

    // covers: desktop.rungic-link-mac/E8
    test('phone numbers formatted; others untouched', () {
      expect(formatPhone('+8613800138000'), '+86 138 0013 8000');
      expect(formatPhone('+86 138 0013 8000'), '+86 138 0013 8000');
      expect(formatPhone('13800138000'), '138 0013 8000');
      expect(formatPhone('8613800138000'), '+86 138 0013 8000');
      expect(formatPhone('10086'), '10086');
      expect(formatPhone('1069384151234'), '1069384151234');
      expect(formatPhone('021 6888 1234'), '021 6888 1234');
      expect(formatPhone('+12025550123'), '+12025550123');
    });
  });

  group('time', () {
    final now = DateTime(2026, 12, 22, 17, 5);   // a Tuesday
    // covers: desktop.rungic-link-mac/E8
    test('today, yesterday, this week, this year, before', () {
      expect(smsWhen(DateTime(2026, 12, 22, 0, 1), now), '00:01');
      expect(smsWhen(DateTime(2026, 12, 22, 9, 7), now), '09:07');
      expect(smsWhen(DateTime(2026, 12, 21, 23, 29), now), '昨天');
      expect(smsWhen(DateTime(2026, 12, 20, 23, 29), now), '周日');
      expect(smsWhen(DateTime(2026, 12, 16, 8, 0), now), '周三');
      expect(smsWhen(DateTime(2026, 12, 15, 8, 0), now), '12/15', reason: 'a week ago: the date');
      expect(smsWhen(DateTime(2026, 1, 5, 8, 0), now), '1/5');
      expect(smsWhen(DateTime(2025, 12, 20, 8, 0), now), '2025/12/20');
    });

    // covers: desktop.rungic-link-mac/E8
    test('around midnight, the new year and a clock ahead', () {
      final jan1 = DateTime(2027, 1, 1, 0, 10);
      expect(smsWhen(DateTime(2026, 12, 31, 23, 59), jan1), '昨天');
      expect(smsWhen(DateTime(2026, 12, 27, 12, 0), jan1), '周日');
      expect(smsWhen(DateTime(2026, 12, 20, 12, 0), jan1), '2026/12/20');
      expect(smsWhen(DateTime(2026, 12, 22, 18, 0), now), '18:00', reason: 'later today on the phone’s clock');
      expect(smsWhen(DateTime(2026, 12, 24, 9, 0), now), '12/24');
    });
  });

  // covers: desktop.rungic-link-mac/E8
  test('SIM tags: the carrier, else the name shortened', () {
    expect(simTag('中国移动'), '移动');
    expect(simTag('中国电信'), '电信');
    expect(simTag('中国联通'), '联通');
    expect(simTag('China Mobile'), '移动');
    expect(simTag('CHN-UNICOM'), '联通');
    expect(simTag('卡 1'), '卡 1');
    expect(simTag('工作手机号码'), '工作手机');
  });

  group('verification code', () {
    // covers: desktop.rungic-link-mac/E8
    test("Kevin's list", () {
      expect(verificationCode('【华为】验证码：175343，用于华为账号登录。转发给他人可能导致账号被盗，请勿泄露。'), '175343');
      expect(verificationCode('【小米】您的验证码：934958，本验证码5分钟内有效，请勿泄露。'), '934958');
      expect(verificationCode('【vivo】开放平台短信验证码：851673，有效期10分钟。'), '851673');
      expect(verificationCode('【OPPO】验证码：519912，30分钟内有效，请勿告知他人。'), '519912');
      expect(verificationCode('【小米】小米账号10*****292登录验证码218846，请勿泄露。'), '218846');
      expect(verificationCode('【妙见岛】您的验证码为：4575，请勿泄露于他人。'), '4575');
      expect(verificationCode('【荣耀】尊敬的开发者，您好！您于2026-12-21提交的应用已通过审核。'), isNull);
      expect(verificationCode('尊敬的客户，您好！您于12月22日拨打了10086，如对服务满意请回复1。'), isNull);
      expect(verificationCode('【余额查询】尊敬的客户，您的138****1234账户余额为 56.20 元。'), isNull);
    });

    // covers: desktop.rungic-link-mac/E8
    test('other words, the code before the word, letters and digits, English', () {
      expect(verificationCode('您的校验码是 8301，请在页面中输入。'), '8301');
      expect(verificationCode('动态码 a7K29x（5分钟内有效）'), 'a7K29x');
      expect(verificationCode('您的动态密码为 66380211'), '66380211');
      expect(verificationCode('认证码：AB12CD'), 'AB12CD');
      expect(verificationCode('175343 是您的华为验证码，请勿泄露。'), '175343');
      expect(verificationCode('G-123456 is your Google verification code.'), '123456');
      expect(verificationCode('Your WhatsApp code: 482-911'), isNull, reason: 'split code: not 4–8 in one piece');
      expect(verificationCode('Your verification code is 739201.'), '739201');
      expect(verificationCode('Use code 5521 to sign in'), '5521');
    });

    // covers: desktop.rungic-link-mac/E8
    test('not a code: amounts, phone numbers, dates, order numbers, masks, no word', () {
      expect(verificationCode('您尾号 4521 的卡 12月21日 18:02 消费 86.00 元。'), isNull, reason: 'no word');
      expect(verificationCode('您的动态码有效期内消费 1234 元，如非本人操作请致电。'), isNull, reason: 'an amount');
      expect(verificationCode('验证码已发送至 138****1234，请查收。'), isNull, reason: 'a masked phone number');
      expect(verificationCode('请拨打 4008208820 获取验证码'), isNull, reason: 'a phone number');
      expect(verificationCode('验证码将于 2026-12-21 过期'), isNull, reason: 'a date');
      expect(verificationCode('验证码将于 2026年12月 过期'), isNull, reason: 'a date');
      expect(verificationCode('您的订单 20261221 已发货，验证码请见 App。'), isNull, reason: 'an order number');
      expect(verificationCode('请勿将验证码告诉他人，订单 12345678 已发货'), isNull, reason: 'another clause');
      expect(verificationCode('【顺丰速运】您的快件已到达丰巢柜，取件码 528114。'), isNull, reason: 'a pickup code is not a login code');
      expect(verificationCode('Scan the barcode 12345678'), isNull);
      expect(verificationCode('验证码：12'), isNull, reason: 'too short');
      expect(verificationCode('验证码：ABCDEF'), isNull, reason: 'letters only');
      expect(verificationCode(''), isNull);
    });
  });
}
