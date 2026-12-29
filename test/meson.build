bootc_test = executable(
    'bootc-status-test',
    files('BootcStatusTest.vala'),
    dependencies: [bootc_status_dep, glib_dep, gio_dep, json_dep],
)

test('bootc-status', bootc_test, args: [meson.current_source_dir() / 'fixtures'])

gaming_test = executable(
    'gaming-test',
    files('GamingTest.vala', 'TempDirFixture.vala'),
    dependencies: [gaming_dep, glib_dep, gio_dep],
)

test('gaming', gaming_test)

app_bridge_test = executable(
    'app-bridge-test',
    files('AppBridgeTest.vala', 'TempDirFixture.vala'),
    dependencies: [app_bridge_dep, glib_dep, gio_dep],
)

test('app-bridge', app_bridge_test)

game_drive_migration_test = executable(
    'game-drive-migration-test',
    files('GameDriveMigrationTest.vala', 'TempDirFixture.vala'),
    dependencies: [migration_dep, glib_dep, gio_dep],
)

test('game-drive-migration', game_drive_migration_test)

tunnel_bridge_test = executable(
    'tunnel-bridge-test',
    files('TunnelBridgeTest.vala', 'TempDirFixture.vala'),
    dependencies: [tunnel_dep, glib_dep, gio_dep],
)

test('tunnel-bridge', tunnel_bridge_test)

game_protection_test = executable(
    'game-protection-test',
    files('GameProtectionTest.vala'),
    dependencies: [game_protection_dep, glib_dep, gio_dep],
)

test('game-protection', game_protection_test)

vr_session_test = executable(
    'vr-session-test',
    files('VrSessionTest.vala'),
    dependencies: [vr_session_dep, glib_dep, gio_dep],
)

test('vr-session', vr_session_test)


# The notification schema the migration moves choices in, compiled for the test alone
id_migration_schemas = custom_target(
    'id-migration-schemas',
    input: 'schemas/id-migration.gschema.xml',
    output: 'gschemas.compiled',
    command: [find_program('glib-compile-schemas'), '--targetdir=@OUTDIR@', meson.current_source_dir() / 'schemas'],
)

test('id-migration', executable(
    'id-migration-test',
    'IdMigrationTest.vala',
    dependencies: [id_migration_dep, glib_dep, gio_dep],
), env: ['GSETTINGS_SCHEMA_DIR=' + meson.current_build_dir(), 'GSETTINGS_BACKEND=memory'],
   depends: id_migration_schemas)
