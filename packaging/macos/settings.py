"""Finder metadata for the approved Carved Stone disk image."""

files = [defines["app"]]
symlinks = {"Applications": "/Applications"}
background = defines["background"]
icon = defines["icon"]
filesystem = "HFS+"
format = "UDZO"
# Finder stores outer window bounds. Leave room for the native title bar above
# the 860 × 366-point background.
window_rect = ((120, 110), (860, 396))
default_view = "icon-view"
show_toolbar = False
show_sidebar = False
show_icon_preview = False
icon_size = 112
text_size = 13
# Finder applies the user's extension preference. Writing FinderInfo to the
# app bundle to hide its extension would invalidate strict signature checks.
icon_locations = {"Huehuecoyotl.app": (236, 207), "Applications": (624, 207)}
