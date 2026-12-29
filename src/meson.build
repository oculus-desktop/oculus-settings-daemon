posix_dep = meson.get_compiler('vala').find_library('posix')

sources = files(
    'AccountsService.vala',
    'Application.vala',
    'Backends/AccentColorManager.vala',
    'Backends/AppBridge.vala',
    'Backends/ApplicationShortcuts.vala',
    'Backends/GameNotifications.vala',
    'Backends/GamepadActivity.vala',
    'Backends/VrSession.vala',
    'Backends/SessionManager.vala',
    'Backends/GamepadNotifier.vala',
    'Backends/GpuChoiceFiles.vala',
    'Backends/Housekeeping.vala',
    'Backends/InterfaceSettings.vala',
    'Backends/KeyboardSettings.vala',
    'Backends/MouseSettings.vala',
    'Backends/NightLightSettings.vala',
    'Backends/GpuMode.vala',
    'Backends/NvidiaSecureBoot.vala',
    'Backends/PowerProfilesSync.vala',
    'Backends/GameDriveMigration.vala',
    'Backends/GameProtection.vala',
    'Backends/GameLauncherGpu.vala',
    'Backends/LutrisGames.vala',
    'Backends/PrefersColorSchemeSettings.vala',
    'Backends/SteamGames.vala',
    'Backends/ThemeFonts.vala',
    'Backends/ThemeWallpaper.vala',
    'Backends/SystemUpdate/Bootc.vala',
    'Backends/SystemUpdate/SystemDSystemUpdate.vala',
    'Backends/SystemUpdate/SystemUpdate.vala',
    'Backends/SystemUpdate/SystemUpdateProvider.vala',
    'Backends/TunnelBridge.vala',
    'DBus/DesktopIntegration.vala',
    'DBus/ShellKeyGrabber.vala',
    'DBus/Sysupdate.vala',
    'Utils/AppBridgePolicy.vala',
    'Utils/BootcStatus.vala',
    'Utils/CallerInfo.vala',
    'Utils/GameDriveMigration.vala',
    'Utils/GameProtection.vala',
    'Utils/GameLaunchers.vala',
    'Utils/IdMigration.vala',
    'Utils/GameQuiet.vala',
    'Utils/GpuLaunch.vala',
    'Utils/LutrisLibrary.vala',
    'Utils/PkUtils.vala',
    'Utils/SessionUtils.vala',
    'Utils/SteamLibrary.vala',
    'Utils/SunriseSunsetCalculator.vala',
    'Utils/SysupdateJob.vala',
    'Utils/SysupdateJobManager.vala',
    'Utils/SysupdateTarget.vala',
    'Utils/TunnelPolicy.vala',
)

args = []
deps = [
    config_dep,
    fwupd_dep,
    gio_dep,
    glib_dep,
    granite_dep,
    gdk_pixbuf_dep,
    gexiv2_dep,
    json_dep,
    libgeoclue_dep,
    manette_dep,
    m_dep,
    posix_dep,
    sqlite_dep,
]

if with_packagekit
    sources += files('Backends/SystemUpdate/PackageKit.vala')
    args += '--define=PACKAGEKIT'
    deps += pk_dep
endif

daemon_executable = executable(
    meson.project_name(),
    sources + files('Main.vala'),
    dependencies: deps,
    vala_args: args,
    install: true,
)

# Parser sources shared with the unit tests (no GUI dependencies)
bootc_status_dep = declare_dependency(sources: files('Utils/BootcStatus.vala'))
app_bridge_dep = declare_dependency(
    sources: files(
        'Utils/AppBridgePolicy.vala', 'Utils/CallerInfo.vala', 'Utils/GameLaunchers.vala', 'Utils/GpuLaunch.vala',
        'Utils/LutrisLibrary.vala', 'Utils/SteamLibrary.vala'
    ),
    dependencies: [posix_dep, sqlite_dep]
)
migration_dep = declare_dependency(
    sources: files('Utils/GameDriveMigration.vala'),
    dependencies: posix_dep
)
id_migration_dep = declare_dependency(sources: files('Utils/IdMigration.vala'))
game_protection_dep = declare_dependency(
    sources: files('Utils/GameProtection.vala')
)
tunnel_dep = declare_dependency(
    sources: files('Utils/TunnelPolicy.vala', 'Utils/CallerInfo.vala'),
    dependencies: posix_dep
)
gaming_dep = declare_dependency(
    sources: files(
        'Utils/GameLaunchers.vala', 'Utils/GameQuiet.vala', 'Utils/GpuLaunch.vala', 'Utils/LutrisLibrary.vala',
        'Utils/SteamLibrary.vala'
    ),
    dependencies: [posix_dep, sqlite_dep]
)

vr_session_dep = declare_dependency(sources: files('Backends/VrSession.vala', 'Backends/SessionManager.vala'))
