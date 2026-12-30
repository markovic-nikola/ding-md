// GLFW's window on Wayland, for window.odin. GLFW counts it in points there and in pixels on X11,
// and raylib and Ding expect pixels, so what goes in and out is converted here. The rest is what
// GLFW has no function for: handing drags to the desktop, the keyboard's state, copied pictures and
// the text selected with the mouse.

#define _GNU_SOURCE
#include "internal.h"

static void listenToOffers(void);

// The name of the desktop entry, set before the window opens.
const char* dingAppId = "";

static double pixels(_GLFWwindow* window)
{
    return window->wl.width > 0 ? (double) window->wl.fbWidth / window->wl.width : 1;
}

static int points(_GLFWwindow* window, int length)
{
    return length == GLFW_DONT_CARE ? length : (int) (length / pixels(window) + 0.5);
}

static void inputCursorPos(_GLFWwindow* window, double x, double y)
{
    _glfwInputCursorPos(window, x * pixels(window), y * pixels(window));
}

// The size in pixels changes along with the framebuffer, also when only the scale does.
static void inputWindowSize(_GLFWwindow* window, int width, int height)
{
    (void) window, (void) width, (void) height;
}

static void inputFramebufferSize(_GLFWwindow* window, int width, int height)
{
    _glfwInputFramebufferSize(window, width, height);
    _glfwInputWindowSize(window, width, height);
}

#define _glfwInputCursorPos inputCursorPos
#define _glfwInputWindowSize inputWindowSize
#define _glfwInputFramebufferSize inputFramebufferSize
#include "wl_window.c"
#undef _glfwInputCursorPos
#undef _glfwInputWindowSize
#undef _glfwInputFramebufferSize

static GLFWbool createWindow(_GLFWwindow* window, const _GLFWwndconfig* wndconfig,
                             const _GLFWctxconfig* ctxconfig, const _GLFWfbconfig* fbconfig)
{
    _GLFWwndconfig config = *wndconfig;
    config.scaleFramebuffer = GLFW_TRUE;
    snprintf(config.wl.appId, sizeof(config.wl.appId), "%s", dingAppId);
    listenToOffers();
    return _glfwCreateWindowWayland(window, &config, ctxconfig, fbconfig);
}

static void getWindowSize(_GLFWwindow* window, int* width, int* height)
{
    _glfwGetFramebufferSizeWayland(window, width, height);
}

static void setWindowSize(_GLFWwindow* window, int width, int height)
{
    _glfwSetWindowSizeWayland(window, points(window, width), points(window, height));
}

static void setWindowSizeLimits(_GLFWwindow* window, int minwidth, int minheight, int maxwidth, int maxheight)
{
    // GLFW reads them from the window, also later on when the window is first shown.
    window->minwidth = points(window, minwidth);
    window->minheight = points(window, minheight);
    window->maxwidth = points(window, maxwidth);
    window->maxheight = points(window, maxheight);
    _glfwSetWindowSizeLimitsWayland(window, window->minwidth, window->minheight, window->maxwidth, window->maxheight);
}

static void getCursorPos(_GLFWwindow* window, double* x, double* y)
{
    _glfwGetCursorPosWayland(window, x, y);
    if (x) *x *= pixels(window);
    if (y) *y *= pixels(window);
}

// A window doesn't know where it is on Wayland, nor does it bring its icon: no need to complain.
static void getWindowPos(_GLFWwindow* window, int* x, int* y)
{
    (void) window;
    if (x) *x = 0;
    if (y) *y = 0;
}

static void setWindowPos(_GLFWwindow* window, int x, int y)
{
    (void) window, (void) x, (void) y;
}

static void setWindowIcon(_GLFWwindow* window, int count, const GLFWimage* images)
{
    (void) window, (void) count, (void) images;
}

#define _glfwConnectWayland connectWayland
static GLFWbool connectWayland(int platformID, _GLFWplatform* platform);
#include "wl_init.c"
#undef _glfwConnectWayland

GLFWbool _glfwConnectWayland(int platformID, _GLFWplatform* platform)
{
    if (!connectWayland(platformID, platform))
        return GLFW_FALSE;
    platform->createWindow = createWindow;
    platform->getWindowSize = getWindowSize;
    platform->setWindowSize = setWindowSize;
    platform->setWindowSizeLimits = setWindowSizeLimits;
    platform->getCursorPos = getCursorPos;
    platform->getWindowPos = getWindowPos;
    platform->setWindowPos = setWindowPos;
    platform->setWindowIcon = setWindowIcon;
    return GLFW_TRUE;
}

// ---- What others offer ---------------------------------------------------------------------

#include "primary-selection-unstable-v1-client-protocol.h"
#define types primary_selection_types
#include "primary-selection-unstable-v1-client-protocol-code.h"
#undef types

// Something copied or selected elsewhere: whether it comes in the form we ask for.
typedef struct Offer
{
    void* object;
    GLFWbool fits;
} Offer;

static struct
{
    struct wl_data_device* device; // beside GLFW's own, which only takes text
    Offer newest, copied;
    struct zwp_primary_selection_device_manager_v1* manager; // NULL where there is no such thing
    struct zwp_primary_selection_device_v1* primary;
    Offer newestSelected, selected;
    struct zwp_primary_selection_source_v1* source; // ours, while the selection is
    char* text; // what we selected
} offers;

static const char* const PICTURE = "image/png";
static const char* const TEXT = "text/plain;charset=utf-8";

// Everything the other side writes once it is asked to, with a zero after it; NULL if it doesn't.
static char* readOffer(int fd, size_t* size)
{
    char* data = NULL;
    size_t room = 0;
    *size = 0;
    for (;;)
    {
        struct pollfd ready = { fd, POLLIN };
        if (room - *size < 4096 + 1)
        {
            room = room * 2 + 65536;
            data = realloc(data, room);
        }
        if (poll(&ready, 1, 2000) <= 0)
            break;
        const ssize_t count = read(fd, data + *size, room - *size - 1);
        if (count < 0 && errno == EINTR)
            continue;
        if (count <= 0)
        {
            close(fd);
            data[*size] = 0;
            return data;
        }
        *size += count;
    }
    close(fd);
    free(data);
    return NULL;
}

static void copiedOffersType(void* user, struct wl_data_offer* offer, const char* type)
{
    if (offers.newest.object == offer && !strcmp(type, PICTURE))
        offers.newest.fits = GLFW_TRUE;
}

static const struct wl_data_offer_listener copiedListener = { copiedOffersType };

static void copiedOffer(void* user, struct wl_data_device* device, struct wl_data_offer* offer)
{
    offers.newest = (Offer) { offer, GLFW_FALSE };
    wl_data_offer_add_listener(offer, &copiedListener, NULL);
}

static void copiedSelection(void* user, struct wl_data_device* device, struct wl_data_offer* offer)
{
    if (offers.copied.object)
        wl_data_offer_destroy(offers.copied.object);
    offers.copied = offer ? offers.newest : (Offer) { 0 };
}

// Files dragged in are GLFW's; what they come with is only let go of here.
static struct wl_data_offer* dragged;

static void dragEnter(void* user, struct wl_data_device* device, uint32_t serial, struct wl_surface* surface,
                      wl_fixed_t x, wl_fixed_t y, struct wl_data_offer* offer)
{
    dragged = offer;
}

static void dragLeave(void* user, struct wl_data_device* device)
{
    if (dragged)
        wl_data_offer_destroy(dragged);
    dragged = NULL;
}

static void dragMotion(void* user, struct wl_data_device* device, uint32_t time, wl_fixed_t x, wl_fixed_t y)
{
}

static void dragDrop(void* user, struct wl_data_device* device)
{
}

static const struct wl_data_device_listener deviceListener =
{
    copiedOffer, dragEnter, dragLeave, dragMotion, dragDrop, copiedSelection
};

static void selectedOffersType(void* user, struct zwp_primary_selection_offer_v1* offer, const char* type)
{
    if (offers.newestSelected.object == offer && !strcmp(type, TEXT))
        offers.newestSelected.fits = GLFW_TRUE;
}

static const struct zwp_primary_selection_offer_v1_listener selectedListener = { selectedOffersType };

static void selectedOffer(void* user, struct zwp_primary_selection_device_v1* device, struct zwp_primary_selection_offer_v1* offer)
{
    offers.newestSelected = (Offer) { offer, GLFW_FALSE };
    zwp_primary_selection_offer_v1_add_listener(offer, &selectedListener, NULL);
}

static void selectedSelection(void* user, struct zwp_primary_selection_device_v1* device, struct zwp_primary_selection_offer_v1* offer)
{
    if (offers.selected.object)
        zwp_primary_selection_offer_v1_destroy(offers.selected.object);
    offers.selected = offer ? offers.newestSelected : (Offer) { 0 };
}

static const struct zwp_primary_selection_device_v1_listener primaryListener = { selectedOffer, selectedSelection };

static void sourceSend(void* user, struct zwp_primary_selection_source_v1* source, const char* type, int fd)
{
    const char* rest = offers.text ? offers.text : "";
    size_t left = strlen(rest);
    while (left > 0)
    {
        struct pollfd ready = { fd, POLLOUT };
        if (poll(&ready, 1, 2000) <= 0)
            break;
        // No more at a time than a pipe that is ready surely takes.
        const ssize_t count = write(fd, rest, left < PIPE_BUF ? left : PIPE_BUF);
        if (count < 0 && errno == EINTR)
            continue;
        if (count <= 0)
            break;
        rest += count;
        left -= count;
    }
    close(fd);
}

static void sourceCancelled(void* user, struct zwp_primary_selection_source_v1* source)
{
    zwp_primary_selection_source_v1_destroy(source);
    if (source == offers.source)
        offers.source = NULL;
}

static const struct zwp_primary_selection_source_v1_listener sourceListener = { sourceSend, sourceCancelled };

static void globalAdded(void* user, struct wl_registry* registry, uint32_t name, const char* interface, uint32_t version)
{
    if (!strcmp(interface, zwp_primary_selection_device_manager_v1_interface.name))
        offers.manager = wl_registry_bind(registry, name, &zwp_primary_selection_device_manager_v1_interface, 1);
}

static void globalRemoved(void* user, struct wl_registry* registry, uint32_t name)
{
}

static const struct wl_registry_listener globalsListener = { globalAdded, globalRemoved };

// Comes before the window has the keyboard, which is when it is first told of offers.
static void listenToOffers(void)
{
    if (!_glfw.wl.seat || offers.device)
        return;
    struct wl_registry* registry = wl_display_get_registry(_glfw.wl.display);
    wl_registry_add_listener(registry, &globalsListener, NULL);
    wl_display_roundtrip(_glfw.wl.display);
    wl_registry_destroy(registry);
    if (_glfw.wl.dataDeviceManager)
    {
        offers.device = wl_data_device_manager_get_data_device(_glfw.wl.dataDeviceManager, _glfw.wl.seat);
        wl_data_device_add_listener(offers.device, &deviceListener, NULL);
    }
    if (offers.manager)
    {
        offers.primary = zwp_primary_selection_device_manager_v1_get_device(offers.manager, _glfw.wl.seat);
        zwp_primary_selection_device_v1_add_listener(offers.primary, &primaryListener, NULL);
    }
}

// The copied picture as a PNG file's bytes, for the caller to free, or NULL.
char* dingClipboardPicture(size_t* size)
{
    int ends[2];
    if (!offers.copied.fits || pipe2(ends, O_CLOEXEC))
        return NULL;
    wl_data_offer_receive(offers.copied.object, PICTURE, ends[1]);
    wl_display_flush(_glfw.wl.display);
    close(ends[1]);
    return readOffer(ends[0], size);
}

// The text selected last in any window, for the caller to free, or NULL.
char* dingSelection(void)
{
    int ends[2];
    size_t size;
    if (offers.text && (offers.source || !offers.manager))
        return strdup(offers.text);
    if (!offers.selected.fits || pipe2(ends, O_CLOEXEC))
        return NULL;
    zwp_primary_selection_offer_v1_receive(offers.selected.object, TEXT, ends[1]);
    wl_display_flush(_glfw.wl.display);
    close(ends[1]);
    return readOffer(ends[0], &size);
}

void dingSetSelection(const char* text)
{
    free(offers.text);
    offers.text = strdup(text);
    if (!offers.manager)
        return;
    struct zwp_primary_selection_source_v1* before = offers.source;
    offers.source = zwp_primary_selection_device_manager_v1_create_source(offers.manager);
    zwp_primary_selection_source_v1_add_listener(offers.source, &sourceListener, NULL);
    zwp_primary_selection_source_v1_offer(offers.source, TEXT);
    zwp_primary_selection_source_v1_offer(offers.source, "text/plain");
    zwp_primary_selection_source_v1_offer(offers.source, "UTF8_STRING");
    zwp_primary_selection_device_v1_set_selection(offers.primary, offers.source, _glfw.wl.serial);
    if (before)
        zwp_primary_selection_source_v1_destroy(before);
}

// ---- For window.odin -----------------------------------------------------------------------

// Lets the desktop carry on with a drag, which moves the window or, from an edge, resizes it. It
// takes the mouse, so the button coming up is told here.
void dingDrag(GLFWwindow* handle, int edge)
{
    _GLFWwindow* window = (_GLFWwindow*) handle;
    if (!window->wl.xdg.toplevel)
        return;
    if (edge == XDG_TOPLEVEL_RESIZE_EDGE_NONE)
        xdg_toplevel_move(window->wl.xdg.toplevel, _glfw.wl.seat, _glfw.wl.serial);
    else
        xdg_toplevel_resize(window->wl.xdg.toplevel, _glfw.wl.seat, _glfw.wl.serial, edge);
    _glfwInputMouseClick(window, GLFW_MOUSE_BUTTON_LEFT, GLFW_RELEASE, 0);
}

void dingWindowMenu(GLFWwindow* handle)
{
    _GLFWwindow* window = (_GLFWwindow*) handle;
    if (window->wl.xdg.toplevel)
        xdg_toplevel_show_window_menu(window->wl.xdg.toplevel, _glfw.wl.seat, _glfw.wl.serial,
                                      (int) window->wl.cursorPosX, (int) window->wl.cursorPosY);
}

// What a key means now: its X keysym, and in `level3` whether AltGr is held.
unsigned int dingKeySymbol(int scancode, int* level3)
{
    const xkb_keysym_t* symbols;
    if (!_glfw.wl.xkb.state)
        return 0;
    *level3 = xkb_state_mod_index_is_active(_glfw.wl.xkb.state, 7, XKB_STATE_MODS_EFFECTIVE) == 1;
    return xkb_state_key_get_syms(_glfw.wl.xkb.state, scancode + 8, &symbols) == 1 ? symbols[0] : 0;
}
