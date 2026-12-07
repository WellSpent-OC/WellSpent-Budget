"""Properties has a door: turned on from Extensions, Houses joins the rail, and
Budgets stays exactly as it was. Off, or on a build whose flag is off, nothing
of Properties shows. Scenarios PROP-01 and PROP-02."""

import unittest

from wellspent_ui import launch_fresh


class Properties(unittest.TestCase):
    def test_turn_on_shows_houses_and_leaves_budgets_alone(self):
        # Scenario PROP-01
        app = launch_fresh(self, extensions=True, properties=True)
        app.new_group("Rentals")
        app.new_budget("Repairs", "300", group="Rentals")
        self.assertFalse(app.shows("Houses", role="push button"))

        app.button("Extensions", within=app.main).press()
        app.wait_shows("Properties", within=app.main, role="label")
        # The card's price line, as the plans say it (ops#449).
        app.wait_shows("Free for 1 property. More properties come with a paid plan.", within=app.main, role="label")
        app.button("Turn on", within=app.main).press()
        app.wait_shows("Houses", role="push button")
        app.picture("desktop-houses")

        # Budgets exactly as before.
        app.button("Budget", within=app.main).press()
        app.wait_shows("Repairs", within=app.main)
        app.group("Rentals")

        # Back in the catalog the card says it is on and opens Houses.
        app.button("Extensions", within=app.main).press()
        app.wait_shows("Turned on", within=app.main, role="label")
        app.button("Open Houses", within=app.main).press()

        # Scenario PROP-02
        # Turned off from Extensions, Houses leaves the rail and Budgets stays.
        app.button("Extensions", within=app.main).press()
        app.button("Turn off", within=app.main).press()
        app.until(lambda: not app.shows("Houses", role="push button"), "Houses to leave the rail")
        self.assertTrue(app.shows("Turn on", within=app.main, role="push button"))
        app.button("Budget", within=app.main).press()
        app.wait_shows("Repairs", within=app.main)

    def test_properties_stays_on_after_the_app_is_closed(self):
        app = launch_fresh(self, extensions=True, properties=True)
        app.button("Extensions", within=app.main).press()
        app.button("Turn on", within=app.main).press()
        app.wait_shows("Houses", role="push button")

        # Scenario PROP-63
        # Closed, as a desktop closes it, and opened again: Properties is
        # still on, and Houses is on the rail.
        app.quit()
        app.launch(**app.launched_with)
        app.wait_shows("Houses", within=app.main, role="push button")
        app.button("Extensions", within=app.main).press()
        app.wait_shows("Turned on", within=app.main, role="label")
        self.assertFalse(app.shows("Turn on", within=app.main, role="push button"), "Properties is off again")

    def test_flag_off_shows_nothing_of_properties(self):
        # Scenario PROP-02: a live build, or the flag off.
        app = launch_fresh(self, extensions=True, properties=False)
        self.assertFalse(app.shows("Houses", role="push button"))
        app.button("Extensions", within=app.main).press()
        # Every extension is behind its own flag, and the catalog lists only
        # those whose flag is on (ops#456): no Properties card, and none of the
        # planned ones.
        app.wait_shows("Extensions", within=app.main, role="label")
        for name in ("Properties", "Settle", "Debt in one place", "Business tools", "Tasks", "Coming later"):
            self.assertFalse(app.shows(name, within=app.main, role="label"), f"the catalog lists {name} with its flag off")
        self.assertFalse(app.shows("Turn on", within=app.main, role="push button"))
        self.assertFalse(app.shows("Open Houses", within=app.main, role="push button"))


if __name__ == "__main__":
    unittest.main()
