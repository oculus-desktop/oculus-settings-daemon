project('com.oculusdesktop.settings-daemon',
    'c', 'vala',
    version: '27.0',
    license: 'GPL3',
    meson_version: '>=0.59.0'
)

gnome = import('gnome')

fwupd_dep = dependency('fwupd')
gio_dep = dependency ('gio-2.0')
glib_dep = dependency('glib-2.0')
granite_dep = dependency('granite-7', version: '>= 7.0.0')
gtk_dep = dependency('gtk4', version: '>=4.20')
gdk_pixbuf_dep = dependency('gdk-pixbuf-2.0')
gexiv2_dep = dependency('gexiv2')
json_dep = dependency('json-glib-1.0')
manette_dep = dependency('manette-0.2')
with_packagekit = get_option('packagekit')
pk_dep = dependency('packagekit-glib2', required: with_packagekit)
sqlite_dep = dependency('sqlite3')
i18n = import('i18n')
gettext_name = meson.project_name()

if fwupd_dep.version().version_compare('>=2.0.0')
    add_project_arguments('--define', 'HAS_FWUPD_2_0', language: 'vala')
endif

add_project_arguments(
    '-DGETTEXT_PACKAGE="@0@"'.format(gettext_name),
    language:'c'
)

cc = meson.get_compiler('c')
m_dep = cc.find_library('m', required : false)
libgeoclue_dep = dependency ('libgeoclue-2.0')

prefix = get_option('prefix')
datadir = prefix / get_option('datadir')
bindir = prefix / get_option('bindir')

conf_data = configuration_data()
conf_data.set('PROJECT_NAME', meson.project_name())
conf_data.set('VERSION', meson.project_version())
conf_data.set('GETTEXT_PACKAGE', gettext_name)
conf_data.set('LOCALEDIR', prefix / get_option('localedir'))

config_file = configure_file(
    input: 'config.vala.in',
    output: 'config.vala',
    configuration: conf_data
)

config_dep = declare_dependency(
    sources: config_file,
    include_directories: include_directories('.')
)

symlink = meson.current_source_dir () / 'meson' / 'create-symlink.sh'

subdir('data')
subdir('po')
subdir('src')
subdir('settings-portal')
subdir('test')

# The whole daemon with test/daemon in place of its entry point, run against fake services on a private bus. Declared
# here because two of its sources are called GameProtection.vala, which only build side by side from a directory above
# both.
daemon_test = executable(
    'daemon-test',
    sources,
    files(
        'test/daemon/fakes.vala',
        'test/daemon/harness.vala',
        'test/daemon/test_bridges.vala',
        'test/daemon/test_gaming.vala',
        'test/daemon/test_hardware.vala',
        'test/daemon/test_portal.vala',
        'test/daemon/test_settings.vala',
        'test/daemon/test_ui.vala',
        'test/daemon/test_updates.vala',
    ),
    dependencies: deps,
    vala_args: args,
    build_by_default: false,
)

# One test per group, each in a process of its own
foreach group : ['settings', 'hardware', 'gaming', 'updates', 'bridges', 'portal', 'ui']
    test(
        'daemon-' + group,
        daemon_test,
        args: [group, meson.project_source_root(), portal_executable, daemon_executable],
        timeout: 120,
    )
endforeach

gnome.post_install(
    glib_compile_schemas: true
)
