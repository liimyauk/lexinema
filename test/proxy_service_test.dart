import 'package:flutter_test/flutter_test.dart';
import 'package:lexinema/services/proxy_service.dart';

/// 系统代理读取契约：与原版启动日志
/// `Applied proxy settings enabled=false usable=false requiresAuth=false` 对齐。
void main() {
  test('无代理：与原版首启日志行逐字一致', () {
    const settings = ProxySettings();
    expect(settings.describe(),
        'Applied proxy settings enabled=false usable=false requiresAuth=false');
    expect(settings.usable, isFalse);
    expect(settings.proxyUri, isNull);
  });

  test('解析 scutil --proxy 的 HTTP 代理', () {
    final settings = ProxyService.parseScutilProxy('''
<dictionary> {
  HTTPEnable : 1
  HTTPPort : 7890
  HTTPProxy : 127.0.0.1
  HTTPSEnable : 1
  HTTPSPort : 7890
  HTTPSProxy : 127.0.0.1
  SOCKSEnable : 0
  ExceptionsList : <array> {
    0 : *.local
  }
}
''');
    expect(settings.enabled, isTrue);
    expect(settings.host, '127.0.0.1');
    expect(settings.port, 7890);
    expect(settings.usable, isTrue);
    expect(settings.requiresAuth, isFalse);
    expect(settings.proxyUri.toString(), 'http://127.0.0.1:7890');
    expect(settings.describe(),
        'Applied proxy settings enabled=true usable=true requiresAuth=false');
  });

  test('带认证的代理与 SOCKS 兜底', () {
    final auth = ProxyService.parseScutilProxy('''
<dictionary> {
  HTTPEnable : 1
  HTTPPort : 3128
  HTTPProxy : proxy.corp
  HTTPProxyUsername : alice
}
''');
    expect(auth.requiresAuth, isTrue);
    expect(auth.username, 'alice');

    final socks = ProxyService.parseScutilProxy('''
<dictionary> {
  SOCKSEnable : 1
  SOCKSPort : 1080
  SOCKSProxy : 127.0.0.1
}
''');
    expect(socks.enabled, isTrue);
    expect(socks.port, 1080);
    expect(socks.proxyUri.toString(), 'http://127.0.0.1:1080');
  });

  test('启用但主机缺失 → enabled 但不可用', () {
    final settings = ProxyService.parseScutilProxy('HTTPEnable : 1\n');
    expect(settings.enabled, isTrue);
    expect(settings.usable, isFalse);
    expect(settings.describe(),
        'Applied proxy settings enabled=true usable=false requiresAuth=false');
  });
}
