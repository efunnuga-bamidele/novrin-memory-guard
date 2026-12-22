# Version comes from the VERSION file: scripts/build-rpm.sh passes --define "pkg_version X.Y.Z" and
# makes Source0 with git archive.
%{!?pkg_version:%{error:build with scripts/build-rpm.sh, which passes --define "pkg_version X.Y.Z"}}
%global plasmoiddir %{_datadir}/plasma/plasmoids/org.novrin.memoryguard
%global libdir %{_datadir}/novrin-memory-guard

Name:           novrin-memory-guard
Version:        %{pkg_version}
Release:        1
Summary:        Keeps the desktop answering when memory runs short
License:        MIT
URL:            https://github.com/efunnuga-bamidele/novrin-memory-guard
Source0:        %{name}-%{version}.tar.gz
BuildArch:      noarch

BuildRequires:  systemd-rpm-macros
%{?systemd_requires}
# What the watchdog, the command and the widget run (Fedora 45 package names).
Requires:       python3
Requires:       systemd
Requires:       /usr/bin/notify-send
Requires:       plasma-workspace
Requires:       plasma5support
# Only to name containers in the list of biggest apps; without it they show by id.
Recommends:     podman
# systemd-oomd is the last resort the guard sits in front of; the guard still works without it.
Recommends:     systemd-oomd-defaults

%description
A memory watchdog for Novrin. A user service waits on the memory pressure
triggers of the kernel and, before the desktop stalls, pauses background work
(file indexing and Novrin Shield's checks) and resumes it when memory clears.
When pressure keeps rising it shows a notification naming the apps that use
the most memory, with a button to close one. Every minute it writes a memory
snapshot to a log under ~/.local/state, so a slowdown can be explained later.
It never closes an app on its own: the system's out-of-memory killer stays
the last resort. The novrin-memory-guard command prints JSON, and a Plasma
widget shows it all in the tray and in a window.

%prep
%setup -q

%build
# Nothing to build: Python, QML and data files.

%install
install -D -m 0755 linux/bin/novrin-memory-guard %{buildroot}%{_bindir}/novrin-memory-guard
install -D -m 0755 linux/libexec/novrin-memory-guard-daemon %{buildroot}%{_libexecdir}/novrin-memory-guard-daemon
find linux/share/novrin_memory_guard -type f -name '*.py' -print0 | while IFS= read -r -d '' src; do
    install -D -m 0644 "${src}" "%{buildroot}%{libdir}/novrin_memory_guard/${src#linux/share/novrin_memory_guard/}"
done
install -D -m 0644 linux/systemd/novrin-memory-guard.service %{buildroot}%{_userunitdir}/novrin-memory-guard.service
install -D -m 0644 packaging/80-novrin-memory-guard.preset %{buildroot}%{_userpresetdir}/80-novrin-memory-guard.preset
install -D -m 0644 linux/applications/org.novrin.memoryguard.desktop %{buildroot}%{_datadir}/applications/org.novrin.memoryguard.desktop
install -D -m 0644 linux/icons/hicolor/scalable/apps/org.novrin.memoryguard.svg %{buildroot}%{_datadir}/icons/hicolor/scalable/apps/org.novrin.memoryguard.svg
install -D -m 0644 linux/icons/hicolor/256x256/apps/org.novrin.memoryguard.png %{buildroot}%{_datadir}/icons/hicolor/256x256/apps/org.novrin.memoryguard.png
find linux/plasmoid/org.novrin.memoryguard -type f -print0 | while IFS= read -r -d '' src; do
    install -D -m 0644 "${src}" "%{buildroot}%{plasmoiddir}/${src#linux/plasmoid/org.novrin.memoryguard/}"
done

# Enabled for every user through the user preset.
%post
%systemd_user_post novrin-memory-guard.service

%preun
%systemd_user_preun novrin-memory-guard.service

%postun
# No restart on upgrade: each person's guard picks up the new files at the next login.
%systemd_user_postun novrin-memory-guard.service

%files
%license LICENSE
%doc README.md CHANGELOG.md docs/cli.md
%{_bindir}/novrin-memory-guard
%{_libexecdir}/novrin-memory-guard-daemon
%{libdir}
%{_userunitdir}/novrin-memory-guard.service
%{_userpresetdir}/80-novrin-memory-guard.preset
%{_datadir}/applications/org.novrin.memoryguard.desktop
%{_datadir}/icons/hicolor/scalable/apps/org.novrin.memoryguard.svg
%{_datadir}/icons/hicolor/256x256/apps/org.novrin.memoryguard.png
%{plasmoiddir}

%changelog
* Tue Dec 22 2026 Bamidele Efunnuga <bamideleefunnuga9@gmail.com> - 1.3.0-1
- Memory Guard for Mac gains cleaning, apps, clutter and disk sections; no changes on Linux

* Mon Dec 21 2026 Bamidele Efunnuga <bamideleefunnuga9@gmail.com> - 1.2.0-1
- Memory Guard for Mac (Apple Silicon and Intel)

* Fri Dec 18 2026 Bamidele Efunnuga <bamideleefunnuga9@gmail.com> - 1.1.3-1
- Opens on the dashboard; tile pictures and the rail's shade show again

* Tue Dec 15 2026 Bamidele Efunnuga <bamideleefunnuga9@gmail.com> - 1.1.2-1
- One row and one budget for an app installed under two ids (Chrome)

* Tue Dec 15 2026 Bamidele Efunnuga <bamideleefunnuga9@gmail.com> - 1.1.1-1
- Apps with no menu entry get a readable name; closing a tiny app no longer says 0.0 GB

* Tue Dec 15 2026 Bamidele Efunnuga <bamideleefunnuga9@gmail.com> - 1.1.0-1
- Settings, per-app budgets, growing-app warning, oomd explanations, tray status; terminals not closable

* Mon Dec 14 2026 Bamidele Efunnuga <bamideleefunnuga9@gmail.com> - 1.0.0-1
- First release
