#!/usr/bin/env python3
"""Source-level guard for #4899; not a replacement for an iPad UI check.

Run: python3 Scripts/test-discover-calendar-tint.py
The calendar always paints a dark canvas. Its iOS navigation controls must not
inherit the explicit, potentially dark tint from the enclosing tab. A toolbar
color scheme alone does not override that tint.
"""
from pathlib import Path
import re
import unittest

ROOT = Path(__file__).resolve().parent.parent


class CalendarNavigationTintTests(unittest.TestCase):
    def test_ios_calendar_overrides_the_parent_tint(self):
        source = (ROOT / "App/DiscoverCalendarView.swift").read_text()
        navigation = source.split('.navigationTitle(L10n.text("Airing Schedule"))', 1)[1]
        ios = navigation.split("#if os(iOS)", 1)[1].split("#endif", 1)[0]
        # Ignore comments: describing the fix must not satisfy the guard.
        ios = re.sub(r"//[^\n]*", "", ios)
        self.assertIn(".toolbarColorScheme(.dark, for: .navigationBar)", ios)
        self.assertIn(".tint(.white)", ios)
        self.assertIn(".foregroundStyle(.white).preferredColorScheme(.dark)", source)


if __name__ == "__main__":
    unittest.main()
