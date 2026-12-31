#include "include/webkit_webview/webkit_webview_plugin.h"

#include <flutter_linux/flutter_linux.h>
#include <gtk/gtk.h>

#include <cstring>
#include <map>
#include <memory>
#include <string>

#include "host_process.h"
#include "value_conversion.h"
#include "webview_core.h"

#define WEBKIT_WEBVIEW_PLUGIN(obj) \
  (G_TYPE_CHECK_INSTANCE_CAST((obj), webkit_webview_plugin_get_type(), WebkitWebviewPlugin))

namespace {

// A web view in this process, or in a webkit_webview_host process.
struct Entry {
  std::unique_ptr<wkwv::WebviewCore> core;
  std::shared_ptr<wkwv::HostProcess> host;
};

}  // namespace

struct _WebkitWebviewPlugin {
  GObject parent_instance;
  FlMethodChannel* channel;
  std::map<int64_t, Entry>* views;
  int64_t next_id;
};

G_DEFINE_TYPE(WebkitWebviewPlugin, webkit_webview_plugin, g_object_get_type())

namespace {

const char kErrorCode[] = "0";

// Sends a web view event to Dart, adding its id.
wkwv::EventSink MakeSink(WebkitWebviewPlugin* self, int64_t id) {
  return [self, id](const char* name, GVariant* args) {
    if (self->channel == nullptr) return;
    g_autoptr(FlValue) map = wkwv::VariantToFlValue(args);
    if (fl_value_get_type(map) != FL_VALUE_TYPE_MAP) {
      fl_value_unref(map);
      map = fl_value_new_map();
    }
    fl_value_set_string_take(map, "id", fl_value_new_int(id));
    fl_method_channel_invoke_method(self->channel, name, map, nullptr, nullptr, nullptr);
  };
}

// Answers |call| from a web view's reply. Holds a reference to the call until then.
wkwv::Reply MakeReply(FlMethodCall* call) {
  g_object_ref(call);
  auto holder = std::shared_ptr<FlMethodCall>(call, [](FlMethodCall* c) { g_object_unref(c); });
  return [holder](GVariant* result, const char* code, const char* message) {
    if (code != nullptr) {
      fl_method_call_respond_error(holder.get(), code, message, nullptr, nullptr);
      return;
    }
    g_autoptr(FlValue) value = result != nullptr ? wkwv::VariantToFlValue(result) : nullptr;
    fl_method_call_respond_success(holder.get(), value, nullptr);
  };
}

FlValue* Lookup(FlValue* map, const char* key) {
  if (map == nullptr || fl_value_get_type(map) != FL_VALUE_TYPE_MAP) return nullptr;
  FlValue* value = fl_value_lookup_string(map, key);
  return value != nullptr && fl_value_get_type(value) != FL_VALUE_TYPE_NULL ? value : nullptr;
}

void CreateInProcess(WebkitWebviewPlugin* self, FlValue* args, FlMethodCall* call) {
  g_autoptr(GVariant) options = g_variant_ref_sink(wkwv::FlValueToVariant(args));
  const int64_t id = self->next_id++;
  // The callback may capture |self| without a reference: the views are owned by the plugin, and
  // a view never runs it after being deleted.
  (*self->views)[id].core = std::make_unique<wkwv::WebviewCore>(
      wkwv::WebviewOptions::FromVariant(options), MakeSink(self, id),
      [self, id]() { self->views->erase(id); });
  g_autoptr(FlValue) result = fl_value_new_int(id);
  fl_method_call_respond_success(call, result, nullptr);
}

void CreateHosted(WebkitWebviewPlugin* self, FlValue* args, FlValue* environment,
                  FlMethodCall* call) {
  std::map<std::string, std::string> env;
  if (fl_value_get_type(environment) == FL_VALUE_TYPE_MAP) {
    for (size_t i = 0; i < fl_value_get_length(environment); ++i) {
      FlValue* key = fl_value_get_map_key(environment, i);
      FlValue* value = fl_value_get_map_value(environment, i);
      if (fl_value_get_type(key) == FL_VALUE_TYPE_STRING &&
          fl_value_get_type(value) == FL_VALUE_TYPE_STRING) {
        env[fl_value_get_string(key)] = fl_value_get_string(value);
      }
    }
  }
  const int64_t id = self->next_id++;
  wkwv::Reply reply = MakeReply(call);
  std::string error;
  auto host = wkwv::HostProcess::Start(
      env, wkwv::FlValueToVariant(args), MakeSink(self, id),
      [reply, id](const char* failure) {
        if (failure != nullptr) {
          reply(nullptr, "host_failed", failure);
        } else {
          g_autoptr(GVariant) result = g_variant_ref_sink(g_variant_new_int64(id));
          reply(result, nullptr, nullptr);
        }
      },
      [self, id]() { self->views->erase(id); }, &error);
  if (host == nullptr) {
    reply(nullptr, "host_failed", error.c_str());
    return;
  }
  (*self->views)[id].host = std::move(host);
}

void Close(Entry& entry) {
  if (entry.core != nullptr) entry.core->Close();
  if (entry.host != nullptr) entry.host->Close();
}

void HandleMethodCall(WebkitWebviewPlugin* self, FlMethodCall* call) {
  const gchar* method = fl_method_call_get_name(call);
  FlValue* args = fl_method_call_get_args(call);

  if (strcmp(method, "clearAll") == 0) {
    for (auto& item : *self->views) Close(item.second);
    wkwv::ClearWebsiteData();
    fl_method_call_respond_success(call, nullptr, nullptr);
    return;
  }
  const bool no_view_id =
      args == nullptr || fl_value_get_type(args) == FL_VALUE_TYPE_NULL ||
      (fl_value_get_type(args) == FL_VALUE_TYPE_MAP && Lookup(args, "viewId") == nullptr);
  if (no_view_id && strcmp(method, "clearCookies") == 0) {
    wkwv::ClearDefaultWebsiteData(WEBKIT_WEBSITE_DATA_COOKIES, MakeReply(call));
    return;
  }
  if (no_view_id && strcmp(method, "clearWebsiteData") == 0) {
    wkwv::ClearDefaultWebsiteData(WEBKIT_WEBSITE_DATA_ALL, MakeReply(call));
    return;
  }
  if (args == nullptr || fl_value_get_type(args) != FL_VALUE_TYPE_MAP) {
    fl_method_call_respond_error(call, kErrorCode, "args is not map", nullptr, nullptr);
    return;
  }
  if (strcmp(method, "create") == 0) {
    FlValue* environment = Lookup(args, "hostEnvironment");
    if (environment != nullptr) {
      CreateHosted(self, args, environment, call);
    } else {
      CreateInProcess(self, args, call);
    }
    return;
  }

  FlValue* id_value = Lookup(args, "viewId");
  auto it = id_value != nullptr && fl_value_get_type(id_value) == FL_VALUE_TYPE_INT
                ? self->views->find(fl_value_get_int(id_value))
                : self->views->end();
  if (it == self->views->end()) {
    // Closing a webview that is already gone (closed by the user a moment ago), or updating or
    // answering navigation decisions for it, is not an error.
    if (strcmp(method, "close") == 0 || strcmp(method, "completeNavigationRequest") == 0 ||
        strcmp(method, "setNavigationRequestEnabled") == 0) {
      fl_method_call_respond_success(call, nullptr, nullptr);
    } else {
      fl_method_call_respond_error(call, kErrorCode, "can not found webview for viewId", nullptr,
                                   nullptr);
    }
    return;
  }

  Entry& entry = it->second;
  if (entry.host != nullptr) {
    // Keeps the host alive while the call is forwarded, should it go away meanwhile.
    std::shared_ptr<wkwv::HostProcess> host = entry.host;
    host->Call(method, wkwv::FlValueToVariant(args), MakeReply(call));
    return;
  }
  g_autoptr(GVariant) variant = g_variant_ref_sink(wkwv::FlValueToVariant(args));
  if (!entry.core->Call(method, variant, MakeReply(call))) {
    fl_method_call_respond_not_implemented(call, nullptr);
  }
}

void MethodCallCallback(FlMethodChannel*, FlMethodCall* call, gpointer user_data) {
  HandleMethodCall(WEBKIT_WEBVIEW_PLUGIN(user_data), call);
}

}  // namespace

static void webkit_webview_plugin_dispose(GObject* object) {
  auto* self = WEBKIT_WEBVIEW_PLUGIN(object);
  // Destroys the web views still open, e.g. headless ones nobody closed before the engine shut
  // down, and stops the host processes. dispose() may run more than once.
  delete self->views;
  self->views = nullptr;
  g_clear_object(&self->channel);
  G_OBJECT_CLASS(webkit_webview_plugin_parent_class)->dispose(object);
}

static void webkit_webview_plugin_class_init(WebkitWebviewPluginClass* klass) {
  G_OBJECT_CLASS(klass)->dispose = webkit_webview_plugin_dispose;
}

static void webkit_webview_plugin_init(WebkitWebviewPlugin* self) {
  self->views = new std::map<int64_t, Entry>();
  self->next_id = 1;
}

void webkit_webview_plugin_register_with_registrar(FlPluginRegistrar* registrar) {
  wkwv::PrepareProcess();
  WebkitWebviewPlugin* plugin =
      WEBKIT_WEBVIEW_PLUGIN(g_object_new(webkit_webview_plugin_get_type(), nullptr));
  g_autoptr(FlStandardMethodCodec) codec = fl_standard_method_codec_new();
  plugin->channel = fl_method_channel_new(fl_plugin_registrar_get_messenger(registrar),
                                          "webkit_webview", FL_METHOD_CODEC(codec));
  // The channel owns the reference handed over here, which keeps the plugin alive for as long as
  // the handler is installed.
  fl_method_channel_set_method_call_handler(plugin->channel, MethodCallCallback, plugin,
                                            g_object_unref);
}
