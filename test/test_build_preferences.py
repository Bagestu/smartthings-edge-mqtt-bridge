"""Profile injection preserves upstream text and supports public/private builds."""
import pathlib
import sys
import tempfile
import unittest

import yaml

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parents[1]))
from build import add_broker_preferences


class ProfilePreferencesTest(unittest.TestCase):
    def profile(self, text, public=True):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        path = pathlib.Path(directory.name) / "switch.yml"
        path.write_text(text, encoding="utf-8")
        add_broker_preferences(path.parent, include_broker=public)
        first = path.read_text(encoding="utf-8")
        add_broker_preferences(path.parent, include_broker=public)
        self.assertEqual(first, path.read_text(encoding="utf-8"), "not idempotent")
        return first, yaml.safe_load(first)["preferences"]

    def test_existing_preferences_preserve_upstream_text(self):
        original = ('name: switch\ncomponents: []\npreferences:\n'
                    '  - name: original\n    title: "Keep on/off verbatim"\n'
                    '    preferenceType: enumeration\n    definition:\n'
                    '      options:\n        on: "on"\n        off: "off"\n')
        text, prefs = self.profile(original)
        self.assertIn(original.split("preferences:\n", 1)[1], text)
        names = {p["name"] for p in prefs}
        self.assertEqual(names, {"original", "stbMqttHost", "stbMqttPort", "stbMqttUser",
                                 "stbMqttPass", "stbAvailMode"})
        availability = next(p for p in prefs if p["name"] == "stbAvailMode")
        self.assertEqual(availability["definition"]["default"], "conservative")
        self.assertEqual(set(availability["definition"]["options"]), {"conservative", "fast"})

    def test_private_build_only_adds_availability(self):
        _, prefs = self.profile("name: switch\ncomponents: []\n", public=False)
        self.assertEqual([p["name"] for p in prefs], ["stbAvailMode"])

    def test_inovelli_multiline_description(self):
        original = ('name: switch\ncomponents: []\npreferences:\n'
                    '  - name: parameter1\n    description: "Speed\n  Default=25 (2.5s)"\n'
                    "    title: 'Dimmer\n  speed'\n    required: false\n")
        text, prefs = self.profile(original)
        self.assertIn('"Speed Default=25 (2.5s)"', text)
        self.assertIn('"Dimmer speed"', text)
        self.assertIn(yaml.safe_load(original)["preferences"][0], prefs)

    def test_empty_preferences(self):
        _, prefs = self.profile("name: switch\ncomponents: []\npreferences: []\n")
        self.assertEqual(len(prefs), 5)

    def test_upgrade_profile_already_containing_broker_settings(self):
        original = ('name: switch\ncomponents: []\npreferences:\n'
                    '- name: stbMqttHost\n  preferenceType: string\n'
                    '  definition: {default: "broker.example"}\n')
        _, prefs = self.profile(original)
        self.assertEqual(len(prefs), 5)
        host = next(p for p in prefs if p["name"] == "stbMqttHost")
        self.assertEqual(host["definition"]["default"], "broker.example")


if __name__ == "__main__":
    unittest.main()
