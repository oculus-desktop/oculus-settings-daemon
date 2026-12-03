bootc_test = executable(
    'bootc-status-test',
    files('BootcStatusTest.vala'),
    dependencies: [bootc_status_dep, glib_dep, gio_dep, json_dep],
)

test('bootc-status', bootc_test, args: [meson.current_source_dir() / 'fixtures'])
