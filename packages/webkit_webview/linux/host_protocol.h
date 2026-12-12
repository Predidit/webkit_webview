#ifndef WEBKIT_WEBVIEW_HOST_PROTOCOL_H_
#define WEBKIT_WEBVIEW_HOST_PROTOCOL_H_

// The plugin and webkit_webview_host talk D-Bus over a private socket pair (no bus daemon).
// The host exports one object; the plugin calls it and listens to its signals.
//
//   Create(a{sv} options)                   creates the web view (once)
//   Call(s method, a{sv} args) -> (b ok, v result, s code, s message)
//   signal Event(s name, a{sv} args)        the web view's events
//
// Method names, arguments, results and events are those of the Dart method channel.

namespace wkwv {

constexpr char kHostObjectPath[] = "/io/github/webkit_webview/Host";
constexpr char kHostInterface[] = "io.github.webkit_webview.Host";
// Descriptor of the host's end of the socket pair, given as --fd=.
constexpr int kHostSocketFd = 3;

constexpr char kHostIntrospection[] =
    "<node>"
    "  <interface name='io.github.webkit_webview.Host'>"
    "    <method name='Create'>"
    "      <arg type='a{sv}' name='options' direction='in'/>"
    "    </method>"
    "    <method name='Call'>"
    "      <arg type='s' name='method' direction='in'/>"
    "      <arg type='a{sv}' name='args' direction='in'/>"
    "      <arg type='b' name='ok' direction='out'/>"
    "      <arg type='v' name='result' direction='out'/>"
    "      <arg type='s' name='code' direction='out'/>"
    "      <arg type='s' name='message' direction='out'/>"
    "    </method>"
    "    <signal name='Event'>"
    "      <arg type='s' name='name'/>"
    "      <arg type='a{sv}' name='args'/>"
    "    </signal>"
    "  </interface>"
    "</node>";

}  // namespace wkwv

#endif  // WEBKIT_WEBVIEW_HOST_PROTOCOL_H_
