#include "value_conversion.h"

#include "webview_core.h"

namespace wkwv {

namespace {

GVariant* Null() { return NewNull(); }

bool HasStringKeys(FlValue* map) {
  const size_t length = fl_value_get_length(map);
  for (size_t i = 0; i < length; ++i) {
    if (fl_value_get_type(fl_value_get_map_key(map, i)) != FL_VALUE_TYPE_STRING) return false;
  }
  return true;
}

template <typename T>
GVariant* NumberList(const GVariantType* type, const T* data, size_t length) {
  GVariantBuilder builder;
  g_variant_builder_init(&builder, G_VARIANT_TYPE("av"));
  for (size_t i = 0; i < length; ++i) {
    if (g_variant_type_equal(type, G_VARIANT_TYPE_DOUBLE)) {
      g_variant_builder_add(&builder, "v", g_variant_new_double(static_cast<double>(data[i])));
    } else {
      g_variant_builder_add(&builder, "v", g_variant_new_int64(static_cast<gint64>(data[i])));
    }
  }
  return g_variant_builder_end(&builder);
}

}  // namespace

GVariant* FlValueToVariant(FlValue* value) {
  if (value == nullptr) return Null();
  switch (fl_value_get_type(value)) {
    case FL_VALUE_TYPE_NULL:
      return Null();
    case FL_VALUE_TYPE_BOOL:
      return g_variant_new_boolean(fl_value_get_bool(value));
    case FL_VALUE_TYPE_INT:
      return g_variant_new_int64(fl_value_get_int(value));
    case FL_VALUE_TYPE_FLOAT:
      return g_variant_new_double(fl_value_get_float(value));
    case FL_VALUE_TYPE_STRING:
      return g_variant_new_string(fl_value_get_string(value));
    case FL_VALUE_TYPE_UINT8_LIST:
      return g_variant_new_fixed_array(G_VARIANT_TYPE_BYTE, fl_value_get_uint8_list(value),
                                       fl_value_get_length(value), sizeof(uint8_t));
    case FL_VALUE_TYPE_INT32_LIST:
      return NumberList(G_VARIANT_TYPE_INT64, fl_value_get_int32_list(value),
                        fl_value_get_length(value));
    case FL_VALUE_TYPE_INT64_LIST:
      return NumberList(G_VARIANT_TYPE_INT64, fl_value_get_int64_list(value),
                        fl_value_get_length(value));
    case FL_VALUE_TYPE_FLOAT_LIST:
      return NumberList(G_VARIANT_TYPE_DOUBLE, fl_value_get_float_list(value),
                        fl_value_get_length(value));
    case FL_VALUE_TYPE_LIST: {
      GVariantBuilder builder;
      g_variant_builder_init(&builder, G_VARIANT_TYPE("av"));
      const size_t length = fl_value_get_length(value);
      for (size_t i = 0; i < length; ++i) {
        g_variant_builder_add(&builder, "v", FlValueToVariant(fl_value_get_list_value(value, i)));
      }
      return g_variant_builder_end(&builder);
    }
    case FL_VALUE_TYPE_MAP: {
      const bool string_keys = HasStringKeys(value);
      GVariantBuilder builder;
      g_variant_builder_init(&builder, string_keys ? G_VARIANT_TYPE_VARDICT : G_VARIANT_TYPE("a{vv}"));
      const size_t length = fl_value_get_length(value);
      for (size_t i = 0; i < length; ++i) {
        FlValue* key = fl_value_get_map_key(value, i);
        GVariant* item = FlValueToVariant(fl_value_get_map_value(value, i));
        if (string_keys) {
          g_variant_builder_add(&builder, "{sv}", fl_value_get_string(key), item);
        } else {
          g_variant_builder_add(&builder, "{vv}", FlValueToVariant(key), item);
        }
      }
      return g_variant_builder_end(&builder);
    }
    default:
      // Float32 lists and custom values are not sent by this plugin.
      return Null();
  }
}

FlValue* VariantToFlValue(GVariant* value) {
  if (IsNull(value)) return fl_value_new_null();
  if (g_variant_is_of_type(value, G_VARIANT_TYPE_VARIANT)) {
    g_autoptr(GVariant) inner = g_variant_get_variant(value);
    return VariantToFlValue(inner);
  }
  if (g_variant_is_of_type(value, G_VARIANT_TYPE_MAYBE)) {
    g_autoptr(GVariant) inner = g_variant_get_maybe(value);
    return VariantToFlValue(inner);
  }
  switch (g_variant_classify(value)) {
    case G_VARIANT_CLASS_BOOLEAN:
      return fl_value_new_bool(g_variant_get_boolean(value));
    case G_VARIANT_CLASS_BYTE:
      return fl_value_new_int(g_variant_get_byte(value));
    case G_VARIANT_CLASS_INT16:
      return fl_value_new_int(g_variant_get_int16(value));
    case G_VARIANT_CLASS_UINT16:
      return fl_value_new_int(g_variant_get_uint16(value));
    case G_VARIANT_CLASS_INT32:
      return fl_value_new_int(g_variant_get_int32(value));
    case G_VARIANT_CLASS_UINT32:
      return fl_value_new_int(g_variant_get_uint32(value));
    case G_VARIANT_CLASS_INT64:
      return fl_value_new_int(g_variant_get_int64(value));
    case G_VARIANT_CLASS_UINT64:
      return fl_value_new_int(static_cast<int64_t>(g_variant_get_uint64(value)));
    case G_VARIANT_CLASS_HANDLE:
      return fl_value_new_int(g_variant_get_handle(value));
    case G_VARIANT_CLASS_DOUBLE:
      return fl_value_new_float(g_variant_get_double(value));
    case G_VARIANT_CLASS_STRING:
    case G_VARIANT_CLASS_OBJECT_PATH:
    case G_VARIANT_CLASS_SIGNATURE:
      return fl_value_new_string(g_variant_get_string(value, nullptr));
    case G_VARIANT_CLASS_ARRAY: {
      if (g_variant_is_of_type(value, G_VARIANT_TYPE_BYTESTRING)) {
        gsize length = 0;
        const auto* data =
            static_cast<const uint8_t*>(g_variant_get_fixed_array(value, &length, sizeof(uint8_t)));
        return fl_value_new_uint8_list(data, length);
      }
      const gsize length = g_variant_n_children(value);
      const bool dictionary =
          g_variant_type_is_dict_entry(g_variant_type_element(g_variant_get_type(value)));
      FlValue* result = dictionary ? fl_value_new_map() : fl_value_new_list();
      for (gsize i = 0; i < length; ++i) {
        g_autoptr(GVariant) child = g_variant_get_child_value(value, i);
        if (dictionary) {
          g_autoptr(GVariant) key = g_variant_get_child_value(child, 0);
          g_autoptr(GVariant) item = g_variant_get_child_value(child, 1);
          fl_value_set_take(result, VariantToFlValue(key), VariantToFlValue(item));
        } else {
          fl_value_append_take(result, VariantToFlValue(child));
        }
      }
      return result;
    }
    case G_VARIANT_CLASS_TUPLE:
    case G_VARIANT_CLASS_DICT_ENTRY: {
      FlValue* result = fl_value_new_list();
      const gsize length = g_variant_n_children(value);
      for (gsize i = 0; i < length; ++i) {
        g_autoptr(GVariant) child = g_variant_get_child_value(value, i);
        fl_value_append_take(result, VariantToFlValue(child));
      }
      return result;
    }
    default:
      return fl_value_new_null();
  }
}

}  // namespace wkwv
