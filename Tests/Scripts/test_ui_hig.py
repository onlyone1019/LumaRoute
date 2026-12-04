"""Unit tests for script/check_ui_hig.py macOS HIG static gate."""
from pathlib import Path
import importlib.util
import unittest

ROOT = Path(__file__).resolve().parents[2]
spec = importlib.util.spec_from_file_location('check_ui_hig', ROOT / 'script/check_ui_hig.py')
hig = importlib.util.module_from_spec(spec)
spec.loader.exec_module(hig)


class UIHIGGateTests(unittest.TestCase):
    def test_repository_views_pass_hig_gate(self):
        checked, errors = hig.check_repository(ROOT)
        self.assertGreater(checked, 10)
        self.assertEqual(errors, [])

    def test_rejects_direct_luma_menu_outside_controls(self):
        bad = 'struct Foo: View { var body: some View { LumaMenu(title: "管理") { Button("A") {} } } }\n'.encode('utf-8')
        errors = hig.check_file_bytes('Sources/LumaRoute/Views/Demo.swift', bad)
        self.assertEqual(len(errors), 1)
        self.assertIn('LumaActionMenu', errors[0])
        self.assertEqual(hig.check_file_bytes('Sources/LumaRoute/Views/Controls.swift', bad), [])

    def test_rejects_shadow_outside_shell(self):
        bad = b'struct Card: View { var body: some View { Text("A").shadow(radius: 4) } }\n'
        errors = hig.check_file_bytes('Sources/LumaRoute/Views/Demo.swift', bad)
        self.assertEqual(len(errors), 1)
        self.assertIn('.shadow', errors[0])
        self.assertEqual(hig.check_file_bytes('Sources/LumaRoute/Views/Shell.swift', bad), [])

    def test_rejects_native_form_and_plain_delete_button(self):
        bad = (
            'struct Demo: View {\n'
            '    var body: some View {\n'
            '        Form { Button("删除") {} }\n'
            '    }\n'
            '}\n'
        ).encode('utf-8')
        errors = hig.check_file_bytes('Sources/LumaRoute/Views/Demo.swift', bad)
        joined = '\n'.join(errors)
        self.assertIn('Form', joined)
        self.assertIn('role: .destructive', joined)

    def test_rejects_mismatched_luma_picker_widths_in_same_settings_group(self):
        bad = (
            'struct DemoSheet: View {\n'
            '    var body: some View {\n'
            '        SettingsGroup {\n'
            '            NativeRow(title: "A") {\n'
            '                LumaPicker("A", selection: $a, value: "A") { Text("A") }.frame(width: 220)\n'
            '            }\n'
            '            NativeRow(title: "B") {\n'
            '                LumaPicker("B", selection: $b, value: "B") { Text("B") }.frame(width: 180)\n'
            '            }\n'
            '        }\n'
            '    }\n'
            '}\n'
        ).encode('utf-8')
        errors = hig.check_file_bytes('Sources/LumaRoute/Views/DemoSheet.swift', bad)
        self.assertEqual(len(errors), 1)
        self.assertIn('220pt', errors[0])
        self.assertIn('180pt', errors[0])

    def test_rejects_sheet_missing_default_action_and_wrong_padding(self):
        bad = (
            'struct DemoSheet: View {\n'
            '    var body: some View {\n'
            '        VStack {\n'
            '            Text("标题").font(.title2.weight(.semibold))\n'
            '            Button("保存") {}.buttonStyle(.borderedProminent)\n'
            '        }.padding(26)\n'
            '    }\n'
            '}\n'
        ).encode('utf-8')
        errors = hig.check_file_bytes('Sources/LumaRoute/Views/DemoSheet.swift', bad)
        joined = '\n'.join(errors)
        self.assertIn('.title2.bold()', joined)
        self.assertIn('.padding(24)', joined)
        self.assertIn('.defaultAction', joined)

    def test_rejects_localized_port_interpolation(self):
        bad = b'struct Demo: View { var body: some View { Text("\\(host):\\(port)") } }\n'
        errors = hig.check_file_bytes('Sources/LumaRoute/Views/Demo.swift', bad)
        self.assertEqual(len(errors), 1)
        self.assertIn('Text(verbatim:', errors[0])
        ok = b'struct Demo: View { var body: some View { Text(verbatim: "\\(host):\\(port)") } }\n'
        self.assertEqual(hig.check_file_bytes('Sources/LumaRoute/Views/Demo.swift', ok), [])


if __name__ == '__main__':
    unittest.main()
