/// A cookie of the current page, as returned by [WebkitWebview.getAllCookies].
///
/// [WebkitWebview.getAllCookies]: package:webkit_webview/webkit_webview.dart
class WebkitCookie {
  WebkitCookie({
    required this.name,
    required this.value,
    required this.domain,
    required this.path,
    required this.expires,
    required this.secure,
    required this.httpOnly,
    required this.sessionOnly,
  });

  factory WebkitCookie.fromJson(Map<String, dynamic> json) {
    return WebkitCookie(
      name: json['name'] as String,
      value: json['value'] as String,
      domain: json['domain'] as String,
      expires: json['expires'] == null
          ? null
          : DateTime.fromMillisecondsSinceEpoch(((json['expires'] as num) * 1000).toInt()),
      httpOnly: json['httpOnly'] as bool? ?? false,
      path: json['path'] as String,
      secure: json['secure'] as bool? ?? false,
      sessionOnly: json['sessionOnly'] as bool? ?? false,
    );
  }

  final String name;
  final String value;
  final String domain;
  final String path;

  /// `null` for a session cookie.
  final DateTime? expires;
  final bool secure;
  final bool httpOnly;

  /// Whether the cookie ends with the session (it has no expiry date).
  final bool sessionOnly;

  Map<String, dynamic> toJson() {
    return <String, dynamic>{
      'name': name,
      'value': value,
      'domain': domain,
      'path': path,
      'expires': expires == null ? null : expires!.millisecondsSinceEpoch ~/ 1000,
      'secure': secure,
      'httpOnly': httpOnly,
      'sessionOnly': sessionOnly,
    };
  }

  @override
  String toString() => 'WebkitCookie($name=$value; domain=$domain; path=$path)';
}
