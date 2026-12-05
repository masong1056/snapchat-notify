# dmgbuild settings. Values arrive through `dmgbuild -D name=value`.
# dmgbuild writes the Finder view settings (.DS_Store) directly, so no Finder
# or GUI session is needed and the layout is the same locally and in CI.
import os

app_path = defines["app"]  # noqa: F821
app_name = os.path.basename(app_path)

format = "UDZO"  # noqa: A001
filesystem = "HFS+"
compression_level = 9

files = [app_path]
symlinks = {"Applications": "/Applications"}

background = defines["background"]  # noqa: F821
icon = defines.get("volume_icon") or None  # noqa: F821

show_status_bar = False
show_tab_view = False
show_toolbar = False
show_pathbar = False
show_sidebar = False
sidebar_width = 0

window_rect = ((200, 140), (660, 420))
default_view = "icon-view"
arrange_by = None
icon_size = 128
text_size = 13
label_pos = "bottom"

icon_locations = {
    app_name: (165, 190),
    "Applications": (495, 190),
}
