/// 日志脱敏——对应原版 `services/logging/log_redactor.dart`。
///
/// 口径：日志是**可验收产物**（差分 harness 会读它），所以既不能缺失、
/// 也不能把凭据写进去。原版对 HTTP 头/查询串/表单字段做掩码。
class LogRedactor {
  LogRedactor({this.mask = '***'});

  final String mask;

  /// 敏感字段名（大小写不敏感）。用非捕获组，避免影响外层分组的编号。
  static final RegExp sensitiveField = RegExp(
    r'(?:password|passwd|pwd|secret|token|api[_-]?key|apikey|credential|session)',
    caseSensitive: false,
  );

  /// `Authorization` / `Cookie` 这类「整行其余部分都是凭据」的头：
  /// 只保留头名，值整段掩码。
  static final RegExp _authHeader = RegExp(
    r'\b(authorization|proxy-authorization|cookie|set-cookie)\b\s*[:=]\s*[^\n]+',
    caseSensitive: false,
  );

  /// `key=value` / `"key": "value"` / `key: value`（键两侧引号保留）。
  static final RegExp _kv = RegExp(
    '(["\']?[A-Za-z0-9_.-]*'
    '${sensitiveField.pattern}'
    '["\']?[A-Za-z0-9_.-]*)'
    r'(\s*[:=]\s*)'
    r'("[^"]*"|\x27[^\x27]*\x27|[^\s,;&]+)',
    caseSensitive: false,
  );

  /// `?a=1&token=xxx` 形态里的 query 参数。
  static final RegExp _queryParam = RegExp(
    r'([?&][A-Za-z0-9_.-]*'
    '${sensitiveField.pattern}'
    r'[A-Za-z0-9_.-]*=[^&\s]*)',
    caseSensitive: false,
  );

  /// 掩码一条日志消息。
  String redact(String message) {
    if (message.isEmpty) return message;
    var out = message;
    out = out.replaceAllMapped(_authHeader, (m) => '${m[1]}: $mask');
    out = out.replaceAllMapped(_kv, (m) => '${m[1]}${m[2]}$mask');
    out = out.replaceAllMapped(
        _queryParam, (m) => '${m[1]!.split('=').first}=$mask');
    return out;
  }

  /// 掩码 HTTP 头的值（键名保留，便于契约比对）。
  Map<String, String> redactHeaders(Map<String, String> headers) => headers.map(
      (key, value) =>
          MapEntry(key, sensitiveField.hasMatch(key) ? mask : redact(value)));

  /// 掩码 URI 里的敏感 query 参数与 userInfo。
  ///
  /// 用 `replace(query: …)` 传「已编码形态」的查询串，而不是
  /// `queryParameters`：后者会重新百分号编码，把掩码变成 `%2A%2A%2A`，
  /// 日志就不可读、也无法与契约字符串对拍。
  Uri redactUri(Uri uri) {
    if (!uri.hasQuery && uri.userInfo.isEmpty) return uri;
    final maskedQuery = uri.query.split('&').map((pair) {
      final index = pair.indexOf('=');
      if (index < 0) return pair;
      final key = Uri.decodeQueryComponent(pair.substring(0, index));
      final value = pair.substring(index + 1);
      return '$key=${sensitiveField.hasMatch(key) ? mask : value}';
    }).join('&');
    return uri.replace(
      userInfo: uri.userInfo.isEmpty ? '' : mask,
      query: maskedQuery,
    );
  }
}
