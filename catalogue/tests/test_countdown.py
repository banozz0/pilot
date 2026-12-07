import datetime
import importlib.util
import sys

from harness import WIDGETS, WidgetTestCase

_spec = importlib.util.spec_from_file_location("countdown_feed", WIDGETS / "countdown" / "feed.py")
feed = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(feed)


class CountdownTests(WidgetTestCase):
    WIDGET = "countdown"

    def test_it_counts_the_days_to_its_date_under_its_label(self):
        ahead = (datetime.date.today() + datetime.timedelta(days=12)).isoformat()
        hero, = self.blocks_of(settings={"label": "Trip", "date": ahead})
        self.assertEqual((hero["type"], hero["value"], hero["unit"], hero["title"]), ("hero", 12, "days", "Trip"))
        self.assertTrue(hero["place"].startswith("left · "), hero)

    def test_its_defaults_answer_without_any_setting(self):
        hero, = self.blocks_of()
        self.assertEqual(hero["title"], "New Year")

    def test_today_one_day_and_a_date_gone_by(self):
        today = datetime.date(2026, 12, 7)
        self.assertEqual(feed.days_line(today, today), ("Today", "", "it is today"))
        self.assertEqual(feed.days_line(today, datetime.date(2026, 12, 8)), (1, "day", "left"))
        self.assertEqual(feed.days_line(today, datetime.date(2026, 12, 4)), (3, "days", "ago"))

    def test_a_date_that_does_not_read_asks_for_one(self):
        hero, = self.blocks_of(settings={"date": "next friday"})
        self.assertEqual(hero["value"], "?")
        self.assertIn("2027-01-01", hero["place"])


if __name__ == "__main__":
    sys.exit(__import__("unittest").main())
