#ifndef WEBKIT_WEBVIEW_VALUE_CONVERSION_H_
#define WEBKIT_WEBVIEW_VALUE_CONVERSION_H_

#include <flutter_linux/flutter_linux.h>
#include <glib.h>

namespace wkwv {

// Converts a method channel value to a GVariant (floating): maps with string keys become a{sv},
// other maps a{vv}, lists av, null wkwv::NewNull().
GVariant* FlValueToVariant(FlValue* value);

// The reverse; maybes and variants are unboxed, any array or tuple becomes a list. |value| may
// be nullptr (null).
FlValue* VariantToFlValue(GVariant* value);

}  // namespace wkwv

#endif  // WEBKIT_WEBVIEW_VALUE_CONVERSION_H_
