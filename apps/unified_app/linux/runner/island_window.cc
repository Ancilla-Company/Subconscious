#include "island_window.h"

#include <gtk/gtk.h>
#ifdef GDK_WINDOWING_X11
#include <gdk/gdkx.h>
#endif

#include <algorithm>
#include <cmath>

namespace {

constexpr char kHostChannel[] = "company.ancilla.subconscious/island";
constexpr char kViewChannel[] = "company.ancilla.subconscious/island_view";
constexpr char kViewArgument[] = "--subconscious-island-view";

// Must match IslandMetrics in lib/features/meeting_island/island_view.dart.
// The window opens at the compact size (IslandMetrics.compactHeight, one row);
// the view asks for more height ("resize") for the detected state, which has a
// folder picker (IslandMetrics.detectedHeight, 76).
// Sizes and positions are GTK (logical) pixels.
constexpr int kExpandedWidth = 380;
constexpr int kExpandedHeight = 40;
constexpr int kCollapsedSize = 48;
// Opacity while nobody is pointing at the island.
constexpr double kIdleOpacity = 0.5;
constexpr int kDefaultTopMargin = 12;

struct IslandHost {
  FlMethodChannel* host_channel = nullptr;
  FlMethodChannel* view_channel = nullptr;
  GtkWidget* window = nullptr;
  FlView* view = nullptr;
  FlValue* payload = nullptr;  // {state, look, collapsed}
  gboolean collapsed = FALSE;
  gboolean dragging = FALSE;
  gint drag_offset_x = 0;
  gint drag_offset_y = 0;
};

IslandHost* host = nullptr;

// ---- Helpers --------------------------------------------------------------

bool read_number(FlValue* map, const char* key, double* out) {
  if (map == nullptr || fl_value_get_type(map) != FL_VALUE_TYPE_MAP) {
    return false;
  }
  FlValue* value = fl_value_lookup_string(map, key);
  if (value == nullptr) return false;
  if (fl_value_get_type(value) == FL_VALUE_TYPE_FLOAT) {
    *out = fl_value_get_float(value);
    return std::isfinite(*out);
  }
  if (fl_value_get_type(value) == FL_VALUE_TYPE_INT) {
    *out = static_cast<double>(fl_value_get_int(value));
    return true;
  }
  return false;
}

bool read_bool(FlValue* map, const char* key, bool fallback) {
  if (map == nullptr || fl_value_get_type(map) != FL_VALUE_TYPE_MAP) {
    return fallback;
  }
  FlValue* value = fl_value_lookup_string(map, key);
  if (value == nullptr || fl_value_get_type(value) != FL_VALUE_TYPE_BOOL) {
    return fallback;
  }
  return fl_value_get_bool(value);
}

void respond(FlMethodCall* call, FlValue* value) {
  g_autoptr(FlMethodResponse) response =
      FL_METHOD_RESPONSE(fl_method_success_response_new(value));
  g_autoptr(GError) error = nullptr;
  if (!fl_method_call_respond(call, response, &error)) {
    g_warning("Failed to respond to an island call: %s", error->message);
  }
}

void respond_error(FlMethodCall* call, const char* code, const char* message) {
  g_autoptr(FlMethodResponse) response =
      FL_METHOD_RESPONSE(fl_method_error_response_new(code, message, nullptr));
  g_autoptr(GError) error = nullptr;
  fl_method_call_respond(call, response, &error);
}

void respond_not_implemented(FlMethodCall* call) {
  g_autoptr(FlMethodResponse) response =
      FL_METHOD_RESPONSE(fl_method_not_implemented_response_new());
  g_autoptr(GError) error = nullptr;
  fl_method_call_respond(call, response, &error);
}

void set_payload(const char* key, FlValue* value) {
  if (host->payload == nullptr) host->payload = fl_value_new_map();
  fl_value_set_string(host->payload, key, value);
}

void merge(FlValue* arguments) {
  if (arguments == nullptr || fl_value_get_type(arguments) != FL_VALUE_TYPE_MAP) {
    return;
  }
  if (FlValue* state = fl_value_lookup_string(arguments, "state")) {
    set_payload("state", state);
  }
  if (FlValue* look = fl_value_lookup_string(arguments, "look")) {
    set_payload("look", look);
  }
}

void push_state() {
  if (host->view_channel == nullptr || host->payload == nullptr) return;
  fl_method_channel_invoke_method(host->view_channel, "state", host->payload,
                                  nullptr, nullptr, nullptr);
}

bool is_x11() {
#ifdef GDK_WINDOWING_X11
  return GDK_IS_X11_DISPLAY(gdk_display_get_default());
#else
  return false;
#endif
}

// Keeps |x|,|y| (the top-left of a window of the given size) inside the work
// area of the monitor it is on or nearest to.
void clamp_to_work_area(gint width, gint height, gint* x, gint* y) {
  GdkDisplay* display = gdk_display_get_default();
  if (display == nullptr) return;
  GdkMonitor* monitor = gdk_display_get_monitor_at_point(display, *x, *y);
  if (monitor == nullptr) monitor = gdk_display_get_primary_monitor(display);
  if (monitor == nullptr) return;
  GdkRectangle area;
  gdk_monitor_get_workarea(monitor, &area);
  *x = std::max(area.x, std::min(*x, area.x + area.width - width));
  *y = std::max(area.y, std::min(*y, area.y + area.height - height));
}

void notify_placement() {
  if (host->window == nullptr || host->host_channel == nullptr) return;
  gint x = 0;
  gint y = 0;
  gtk_window_get_position(GTK_WINDOW(host->window), &x, &y);
  g_autoptr(FlValue) placement = fl_value_new_map();
  fl_value_set_string_take(placement, "x", fl_value_new_float(x));
  fl_value_set_string_take(placement, "y", fl_value_new_float(y));
  fl_value_set_string_take(placement, "collapsed",
                           fl_value_new_bool(host->collapsed));
  fl_method_channel_invoke_method(host->host_channel, "placement", placement,
                                  nullptr, nullptr, nullptr);
}

// ---- Window ---------------------------------------------------------------

void first_frame_cb(FlView* view, gpointer user_data) {
  if (host->window != nullptr) gtk_widget_show(host->window);
}

void close_window() {
  host->dragging = FALSE;
  // No tooltip outlives the window.
  if (host->view != nullptr) {
    gtk_widget_set_tooltip_text(GTK_WIDGET(host->view), nullptr);
  }
  if (host->view_channel != nullptr) {
    fl_method_channel_set_method_call_handler(host->view_channel, nullptr,
                                              nullptr, nullptr);
    g_clear_object(&host->view_channel);
  }
  if (host->window != nullptr) {
    GtkWidget* window = host->window;
    host->window = nullptr;
    host->view = nullptr;
    gtk_widget_destroy(window);
  }
}

// Returns an error message, or nullptr on success.
const char* open_window(FlValue* arguments) {
  if (host->window != nullptr) {
    merge(arguments);
    push_state();
    return nullptr;
  }
  FlValue* placement = fl_value_lookup_string(arguments, "placement");
  host->collapsed = read_bool(placement, "collapsed", false);
  g_clear_pointer(&host->payload, fl_value_unref);
  host->payload = fl_value_new_map();
  fl_value_set_string_take(host->payload, "collapsed",
                           fl_value_new_bool(host->collapsed));
  merge(arguments);

  const gint width = host->collapsed ? kCollapsedSize : kExpandedWidth;
  const gint height = host->collapsed ? kCollapsedSize : kExpandedHeight;

  GtkWidget* window = gtk_window_new(GTK_WINDOW_TOPLEVEL);
  gtk_window_set_title(GTK_WINDOW(window), "Subconscious island");
  gtk_window_set_decorated(GTK_WINDOW(window), FALSE);
  gtk_window_set_keep_above(GTK_WINDOW(window), TRUE);
  gtk_window_set_skip_taskbar_hint(GTK_WINDOW(window), TRUE);
  gtk_window_set_skip_pager_hint(GTK_WINDOW(window), TRUE);
  gtk_window_set_accept_focus(GTK_WINDOW(window), FALSE);
  gtk_window_set_focus_on_map(GTK_WINDOW(window), FALSE);
  gtk_window_set_type_hint(GTK_WINDOW(window), GDK_WINDOW_TYPE_HINT_UTILITY);
  gtk_window_stick(GTK_WINDOW(window));
  gtk_widget_set_opacity(window, kIdleOpacity);
  gtk_widget_set_size_request(window, width, height);
  gtk_window_set_default_size(GTK_WINDOW(window), width, height);
  // A transparent window lets the island's rounded corners show the desktop.
  GdkScreen* screen = gtk_widget_get_screen(window);
  GdkVisual* visual = gdk_screen_get_rgba_visual(screen);
  if (visual != nullptr) gtk_widget_set_visual(window, visual);
  gtk_widget_set_app_paintable(window, TRUE);

  // Saved position, or the top centre of the primary monitor. Wayland does not
  // let a client place its windows; the move is then ignored.
  gint x = 0;
  gint y = 0;
  double saved_x = 0;
  double saved_y = 0;
  if (read_number(placement, "x", &saved_x) &&
      read_number(placement, "y", &saved_y)) {
    x = static_cast<gint>(std::lround(saved_x));
    y = static_cast<gint>(std::lround(saved_y));
  } else {
    GdkDisplay* display = gdk_display_get_default();
    GdkMonitor* monitor =
        display != nullptr ? gdk_display_get_primary_monitor(display) : nullptr;
    GdkRectangle area = {0, 0, 1280, 720};
    if (monitor != nullptr) gdk_monitor_get_workarea(monitor, &area);
    x = area.x + (area.width - width) / 2;
    y = area.y + kDefaultTopMargin;
  }
  clamp_to_work_area(width, height, &x, &y);
  gtk_window_move(GTK_WINDOW(window), x, y);

  g_autoptr(FlDartProject) project = fl_dart_project_new();
  char* dart_arguments[] = {const_cast<char*>(kViewArgument), nullptr};
  fl_dart_project_set_dart_entrypoint_arguments(project, dart_arguments);
  FlView* view = fl_view_new(project);
  GdkRGBA clear = {0, 0, 0, 0};
  fl_view_set_background_color(view, &clear);
  gtk_widget_show(GTK_WIDGET(view));
  gtk_container_add(GTK_CONTAINER(window), GTK_WIDGET(view));

  FlEngine* engine = fl_view_get_engine(view);
  g_autoptr(FlStandardMethodCodec) codec = fl_standard_method_codec_new();
  host->view_channel = fl_method_channel_new(
      fl_engine_get_binary_messenger(engine), kViewChannel,
      FL_METHOD_CODEC(codec));
  fl_method_channel_set_method_call_handler(
      host->view_channel,
      [](FlMethodChannel* channel, FlMethodCall* call, gpointer user_data) {
        const gchar* method = fl_method_call_get_name(call);
        FlValue* args = fl_method_call_get_args(call);
        if (g_strcmp0(method, "ready") == 0) {
          respond(call, host->payload);
        } else if (g_strcmp0(method, "control") == 0) {
          if (args != nullptr && host->host_channel != nullptr) {
            fl_method_channel_invoke_method(host->host_channel, "control", args,
                                            nullptr, nullptr, nullptr);
          }
          respond(call, nullptr);
        } else if (g_strcmp0(method, "tooltip") == 0) {
          // A native tooltip: the window is exactly its content size, so a
          // Flutter tooltip would be clipped. A null or empty text clears it.
          if (host->view != nullptr) {
            const gchar* text = nullptr;
            if (args != nullptr && fl_value_get_type(args) == FL_VALUE_TYPE_MAP) {
              FlValue* value = fl_value_lookup_string(args, "text");
              if (value != nullptr &&
                  fl_value_get_type(value) == FL_VALUE_TYPE_STRING) {
                text = fl_value_get_string(value);
              }
            }
            gtk_widget_set_tooltip_text(GTK_WIDGET(host->view),
                                        (text != nullptr && text[0] != '\0')
                                            ? text
                                            : nullptr);
          }
          g_autoptr(FlValue) answer = fl_value_new_bool(TRUE);
          respond(call, answer);
        } else if (g_strcmp0(method, "active") == 0) {
          // Half transparent until the pointer is on the island or it is used.
          if (host->window != nullptr) {
            gtk_widget_set_opacity(host->window,
                                   read_bool(args, "active", false) ? 1.0 : kIdleOpacity);
          }
          respond(call, nullptr);
        } else if (g_strcmp0(method, "resize") == 0) {
          double w = 0;
          double h = 0;
          if (!read_number(args, "width", &w) ||
              !read_number(args, "height", &h) || w <= 0 || h <= 0) {
            respond_error(call, "invalid_arguments",
                          "Expected width and height.");
            return;
          }
          host->collapsed = read_bool(args, "collapsed", host->collapsed);
          set_payload("collapsed", fl_value_new_bool(host->collapsed));
          if (host->window != nullptr) {
            const gint width = static_cast<gint>(std::lround(w));
            const gint height = static_cast<gint>(std::lround(h));
            gint x = 0;
            gint y = 0;
            gtk_window_get_position(GTK_WINDOW(host->window), &x, &y);
            clamp_to_work_area(width, height, &x, &y);
            gtk_widget_set_size_request(host->window, width, height);
            gtk_window_resize(GTK_WINDOW(host->window), width, height);
            gtk_window_move(GTK_WINDOW(host->window), x, y);
          }
          notify_placement();
          respond(call, nullptr);
        } else if (g_strcmp0(method, "dragStart") == 0) {
          // Moving by the pointer position works on X11. A Wayland client
          // cannot place its window, so there the island stays where the
          // compositor put it.
          if (host->window != nullptr && is_x11()) {
            GdkDisplay* display = gdk_display_get_default();
            GdkDevice* pointer =
                gdk_seat_get_pointer(gdk_display_get_default_seat(display));
            gint px = 0;
            gint py = 0;
            gdk_device_get_position(pointer, nullptr, &px, &py);
            gint wx = 0;
            gint wy = 0;
            gtk_window_get_position(GTK_WINDOW(host->window), &wx, &wy);
            host->drag_offset_x = px - wx;
            host->drag_offset_y = py - wy;
            host->dragging = TRUE;
          }
          respond(call, nullptr);
        } else if (g_strcmp0(method, "dragMove") == 0) {
          if (host->window != nullptr && host->dragging) {
            GdkDisplay* display = gdk_display_get_default();
            GdkDevice* pointer =
                gdk_seat_get_pointer(gdk_display_get_default_seat(display));
            gint px = 0;
            gint py = 0;
            gdk_device_get_position(pointer, nullptr, &px, &py);
            gtk_window_move(GTK_WINDOW(host->window), px - host->drag_offset_x,
                            py - host->drag_offset_y);
          }
          respond(call, nullptr);
        } else if (g_strcmp0(method, "dragEnd") == 0) {
          if (host->window != nullptr && host->dragging) {
            host->dragging = FALSE;
            gint x = 0;
            gint y = 0;
            gint width = 0;
            gint height = 0;
            gtk_window_get_position(GTK_WINDOW(host->window), &x, &y);
            gtk_window_get_size(GTK_WINDOW(host->window), &width, &height);
            clamp_to_work_area(width, height, &x, &y);
            gtk_window_move(GTK_WINDOW(host->window), x, y);
            notify_placement();
          }
          respond(call, nullptr);
        } else {
          respond_not_implemented(call);
        }
      },
      nullptr, nullptr);

  host->window = window;
  host->view = view;
  // Show the window once the first frame is drawn.
  g_signal_connect(view, "first-frame", G_CALLBACK(first_frame_cb), nullptr);
  gtk_widget_realize(GTK_WIDGET(view));
  return nullptr;
}

void host_method_cb(FlMethodChannel* channel, FlMethodCall* call,
                    gpointer user_data) {
  const gchar* method = fl_method_call_get_name(call);
  FlValue* args = fl_method_call_get_args(call);
  if (g_strcmp0(method, "capabilities") == 0) {
    // X11 and Wayland have no per-window exclusion from screen capture.
    g_autoptr(FlValue) capabilities = fl_value_new_map();
    fl_value_set_string_take(capabilities, "available", fl_value_new_bool(TRUE));
    fl_value_set_string_take(capabilities, "hiddenFromCapture",
                             fl_value_new_bool(FALSE));
    respond(call, capabilities);
  } else if (g_strcmp0(method, "hide") == 0) {
    close_window();
    respond(call, nullptr);
  } else if (g_strcmp0(method, "show") == 0) {
    if (args == nullptr || fl_value_get_type(args) != FL_VALUE_TYPE_MAP) {
      respond_error(call, "invalid_arguments", "Expected an argument map.");
      return;
    }
    const char* error = open_window(args);
    if (error != nullptr) {
      respond_error(call, "island_failed", error);
    } else {
      respond(call, nullptr);
    }
  } else if (g_strcmp0(method, "update") == 0) {
    if (host->window != nullptr) {
      merge(args);
      gtk_window_set_keep_above(GTK_WINDOW(host->window), TRUE);
      push_state();
    }
    respond(call, nullptr);
  } else {
    respond_not_implemented(call);
  }
}

}  // namespace

void island_host_new(FlBinaryMessenger* messenger) {
  if (host != nullptr) return;
  host = new IslandHost();
  g_autoptr(FlStandardMethodCodec) codec = fl_standard_method_codec_new();
  host->host_channel =
      fl_method_channel_new(messenger, kHostChannel, FL_METHOD_CODEC(codec));
  fl_method_channel_set_method_call_handler(host->host_channel, host_method_cb,
                                            nullptr, nullptr);
}
