import datetime
import importlib.util
import sys

from harness import WIDGETS, WidgetTestCase

_spec = importlib.util.spec_from_file_location("moon_feed", WIDGETS / "moon-phase" / "feed.py")
feed = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(feed)

UTC = datetime.timezone.utc


class MoonPhaseTests(WidgetTestCase):
    WIDGET = "moon-phase"

    def test_it_answers_one_hero_with_the_share_lit(self):
        hero, = self.blocks_of()
        self.assertEqual(hero["type"], "hero")
        self.assertTrue(0 <= hero["value"] <= 100, hero)
        self.assertEqual(hero["unit"], "% lit")
        self.assertIn(hero["glyph"], [glyph for _, _, glyph in feed.PHASES])

    def test_known_new_and_full_moons(self):
        # 2024-01-11 11:57 UTC was a new moon, 2024-01-25 17:54 UTC a full one (timeanddate.com).
        new = feed.blocks(datetime.datetime(2024, 1, 11, 12, 0, tzinfo=UTC))[0]
        full = feed.blocks(datetime.datetime(2024, 1, 25, 18, 0, tzinfo=UTC))[0]
        self.assertEqual((new["title"], new["value"] <= 2), ("New moon", True))
        self.assertEqual((full["title"], full["value"] >= 98), ("Full moon", True))
        self.assertEqual(full["place"], "Full moon tonight")


if __name__ == "__main__":
    sys.exit(__import__("unittest").main())
