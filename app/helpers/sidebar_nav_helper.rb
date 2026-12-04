# frozen_string_literal: true

# The look of one sidebar row, handed out from one place.
#
# It was written out by hand at five call sites (_navigation_item,
# _global_search_nav_item, the assistant button in
# _navigation_application, NeoSidebarProjectItemComponent). Every one of them
# carried the same class string, and when the shell went one step darker
# (designer, 07.09.2026) every one of them had to be corrected in the same way.
# A rule that has to be applied by hand in five places is not a convention, it
# is a missing component.
#
# The search on top of the app rows (_global_search_nav_item) is no row any
# more: it is a field, a button drawn like an input, with a class of its own
# (.nav-search). Its classes and the labels of its shortcut come from here
# as well.
#
# What the classes mean lives in app/assets/stylesheets/components/sidebar_nav.css;
# only the box (spacing, radius, layout) stays in Tailwind, because that part
# really is per call site - the account sub-items sit tighter than the main rows.
module SidebarNavHelper
  ROW_BASE = 'sidebar-row flex items-center gap-2 text-sm cursor-pointer rounded transition-colors'
  ROW_SPACING = 'px-4 py-2'

  SEARCH_FIELD = 'nav-search'
  # The shortcut at the field's right edge, in the type of a key.
  SEARCH_KEYS = 'nav-search__keys font-mono text-[11px]'
  # One label per platform, keyed by the value the head script of the layout
  # writes to <html data-keys>; the stylesheet shows the label of that value.
  # The keys as an English keyboard prints them, in both languages alike.
  SEARCH_KEY_LABELS = { 'apple' => '⌘K', 'other' => 'Ctrl K' }.freeze

  # `spacing: nil` for a caller that sets its own padding.
  def sidebar_row_classes(active:, spacing: ROW_SPACING, extra: nil)
    [ROW_BASE, spacing, ('sidebar-row--active' if active), extra].compact.join(' ')
  end

  # The icon inside such a row. A class rather than a colour, so the row's own
  # state decides it (see the stylesheet's .sidebar-row--active .sidebar-row__icon).
  def sidebar_row_icon_classes(extra = nil)
    ['sidebar-row__icon shrink-0', extra].compact.join(' ')
  end

  def sidebar_search_classes
    SEARCH_FIELD
  end

  def sidebar_search_keys_classes
    SEARCH_KEYS
  end

  def sidebar_search_key_labels
    SEARCH_KEY_LABELS
  end
end
