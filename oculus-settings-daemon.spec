
Name:           oculus-settings-daemon
Version:        27.0
Release:        %autorelease -b 35
Summary:        Background service for system settings
License:        GPL-3.0-or-later
URL:            https://github.com/oculus-desktop/oculus-settings-daemon
# This spec lives in the source repository; the archive is "git archive" of the released commit
Source0:        %{name}-%{version}.tar.gz

BuildRequires:  meson
BuildRequires:  xorg-x11-server-Xvfb
BuildRequires:  dbus-daemon
BuildRequires:  gcc
BuildRequires:  vala
BuildRequires:  gettext
BuildRequires:  desktop-file-utils
BuildRequires:  libappstream-glib
BuildRequires:  sassc
BuildRequires:  git
BuildRequires:  pkgconfig(accountsservice)
BuildRequires:  pkgconfig(dbus-1)
BuildRequires:  pkgconfig(fwupd)
BuildRequires:  pkgconfig(gdk-pixbuf-2.0)
BuildRequires:  pkgconfig(gexiv2)
BuildRequires:  pkgconfig(gio-2.0)
BuildRequires:  pkgconfig(glib-2.0)
BuildRequires:  pkgconfig(granite-9)
BuildRequires:  pkgconfig(gtk4)
BuildRequires:  pkgconfig(json-glib-1.0)
BuildRequires:  pkgconfig(libgeoclue-2.0)
BuildRequires:  pkgconfig(manette-0.2)
BuildRequires:  pkgconfig(sqlite3)
BuildRequires:  pkgconfig(systemd)
BuildRequires:  geoclue2-devel

Requires:       bootc
Requires:       polkit
# Tokyo's fonts, Omarchy's defaults
Requires:       adwaita-sans-fonts
Requires:       jetbrains-mono-fonts
Requires:       liberation-sans-fonts

BuildRequires:  systemd-rpm-macros

%description
Keeps settings that need a service in step: updates, firmware, appearance and
the portal that hands them to apps.

It originated at elementary OS (https://github.com/elementary/settings-daemon)
and is now maintained by Oculus Desktop.

%prep
%autosetup

%build
%meson 
%meson_build

%install
%meson_install
%find_lang com.oculusdesktop.settings-daemon

%check
# as the repositories' CI runs them: a virtual X display, no accessibility bus, software rendering
export LANG=C.UTF-8 NO_AT_BRIDGE=1 GTK_A11Y=none GSK_RENDERER=cairo GSETTINGS_BACKEND=memory GDK_BACKEND=x11
export XDG_RUNTIME_DIR="$(mktemp -d)"
# daemon-settings decodes an SVG, and glycin's sandbox cannot start in a build root; CI runs it
xvfb-run -a -s '-screen 0 1280x800x24' dbus-run-session -- meson test -C %{_vpath_builddir} --print-errorlogs --timeout-multiplier 3 \
    $(meson test -C %{_vpath_builddir} --list | grep -v 'daemon-settings$')

%post
%systemd_post com.oculusdesktop.settings-daemon.check-for-firmware-updates.service com.oculusdesktop.settings-daemon.check-for-firmware-updates.timer
%systemd_user_post com.oculusdesktop.settings-daemon.service com.oculusdesktop.settings-daemon.system-update.service com.oculusdesktop.settings-daemon.system-update.timer com.oculusdesktop.settings-daemon.xdg-desktop-portal.service

%preun
%systemd_preun com.oculusdesktop.settings-daemon.check-for-firmware-updates.service com.oculusdesktop.settings-daemon.check-for-firmware-updates.timer
%systemd_user_preun com.oculusdesktop.settings-daemon.service com.oculusdesktop.settings-daemon.system-update.service com.oculusdesktop.settings-daemon.system-update.timer com.oculusdesktop.settings-daemon.xdg-desktop-portal.service

%postun
%systemd_postun com.oculusdesktop.settings-daemon.check-for-firmware-updates.service com.oculusdesktop.settings-daemon.check-for-firmware-updates.timer
%systemd_user_postun com.oculusdesktop.settings-daemon.service com.oculusdesktop.settings-daemon.system-update.service com.oculusdesktop.settings-daemon.system-update.timer com.oculusdesktop.settings-daemon.xdg-desktop-portal.service

%files -f com.oculusdesktop.settings-daemon.lang
%license LICENSE
%{_bindir}/com.oculusdesktop.settings-daemon
%{_unitdir}/com.oculusdesktop.settings-daemon.check-for-firmware-updates.service
%{_unitdir}/com.oculusdesktop.settings-daemon.check-for-firmware-updates.timer
%{_userunitdir}/com.oculusdesktop.settings-daemon.service
%{_userunitdir}/com.oculusdesktop.settings-daemon.system-update.service
%{_userunitdir}/com.oculusdesktop.settings-daemon.system-update.timer
%{_userunitdir}/com.oculusdesktop.settings-daemon.xdg-desktop-portal.service
%{_libexecdir}/com.oculusdesktop.settings-daemon.xdg-desktop-portal
%{_datadir}/accountsservice/
%{_datadir}/dbus-1/interfaces/
%{_datadir}/dbus-1/services/org.freedesktop.impl.portal.desktop.oculus.settings-daemon.service
%{_datadir}/glib-2.0/schemas/com.oculusdesktop.settings-daemon.gschema.xml
%{_metainfodir}/com.oculusdesktop.settings-daemon.metainfo.xml
%{_datadir}/oculus/
%{_datadir}/xdg-desktop-portal/portals/com.oculusdesktop.settings-daemon.portal

%changelog
%autochangelog
