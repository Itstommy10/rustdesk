set -eu
cp -R /input/. .
export XDG_RUNTIME_DIR="$(mktemp -d)"
cat /etc/os-release | grep PRETTY_NAME
dpkg-query -W libgtk-3-0 libc6 libwayland-client0
mkdir -p "$HOME/.config/rustdesk"
printf "[options]\ncustom-rendezvous-server = '127.0.0.1'\n" > "$HOME/.config/rustdesk/RustDesk2.toml"
protocol=/usr/share/wayland-protocols/unstable/keyboard-shortcuts-inhibit/keyboard-shortcuts-inhibit-unstable-v1.xml
flags=()
if [ -f "$protocol" ]; then
  wayland-scanner client-header "$protocol" keyboard-shortcuts-inhibit-unstable-v1-client-protocol.h
  wayland-scanner code "$protocol" protocol.c
  gcc -c protocol.c
  flags+=(-DHAS_KEYBOARD_SHORTCUTS_INHIBIT protocol.o)
fi
for variant in master pr; do
  mkdir "$variant"
  cp -a package/{data,lib} "$variant/"
  app=master.cc
  if [ "$variant" = pr ]; then app=my_application.cc; fi
  echo "Compiling $variant"
  g++ -std=c++14 -Wall -Werror -O2 -I. '-DAPPLICATION_ID="com.carriez.flutter_hbb"' -o "$variant/rustdesk" main.cc "$app" wayland_shortcuts_inhibit.cc bump_mouse.cc bump_mouse_x11.cc flutter/generated_plugin_registrant.cc "${flags[@]}" \
    -L"$PWD/$variant/lib" -Wl,-rpath,'$ORIGIN/lib' -lflutter_linux_gtk "$PWD/$variant"/lib/lib*plugin.so -ldl $(pkg-config --cflags --libs gtk+-3.0 wayland-client)
  if ldd "$variant/rustdesk" "$variant/lib/librustdesk.so" |grep 'not found'; then exit 1; fi
  nm -Du "$variant/rustdesk" | awk '{print $2}' | grep '^gdk_' | sort > "$variant/gdk"
done
for f in master.cc my_application.cc; do
  g++ -std=c++14 -I. -DHAS_KEYBOARD_SHORTCUTS_INHIBIT '-DAPPLICATION_ID="com.carriez.flutter_hbb"' -E -P $(pkg-config --cflags gtk+-3.0 wayland-client) -x c++ - < "$f" | sed '/^$/d' > "$f.i"
  g++ -O2 -std=c++14 -x c++-cpp-output -c - < "$f.i" -o "$f.o"
done
cmp master.cc.i my_application.cc.i
echo "Bionic x86_64 preprocessed runner matches master"
cmp master.cc.o my_application.cc.o
echo "Bionic x86_64 object matches master"
cmp master/gdk pr/gdk
echo "GDK imports match master"
for d in package prev nightly master pr; do
  echo "$d librustdesk.so"
  nm -Du "$d/lib/librustdesk.so" | grep 'fcntl64' || true
done
for old in prev nightly; do
  for variant in master pr; do
    cp -R "$old" "$variant-$old"
    cp "$variant/rustdesk" "$variant-$old/rustdesk"
  done
done
echo 'New GDK symbols in the PR'
comm -13 master/gdk pr/gdk
cat > launch.sh <<'SHELL'
set -eu
unset GDK_BACKEND WAYLAND_DISPLAY
export LIBGL_ALWAYS_SOFTWARE=1
export XDG_SESSION_TYPE=x11
openbox >wm.log 2>&1 &
sleep 1
cat > launch.py <<'PY'
import os,signal,subprocess as sp,sys,time,pathlib
mode=sys.argv[1]
observed={}
for variant in ['package','master','pr','prev','master-prev','pr-prev','nightly','master-nightly','pr-nightly']:
    for cmd in ['--no-server','--cm']:
        log=pathlib.Path(mode+variant+cmd+'.log')
        with log.open('wb') as output:
            p=sp.Popen([os.path.abspath(variant+'/rustdesk'),cmd],stdout=output,stderr=sp.STDOUT,start_new_session=True)
        try:
            for i in range(34):
                txt=log.read_text(errors='replace')
                if 'launch args:' in txt or p.poll()!=None or 'Failed to initialize GLArea' in txt: break
                time.sleep(.2)
            time.sleep(1 if p.poll()==None else 0)
            txt=log.read_text(errors='replace')
            dart='launch args:' in txt
            live=p.poll()==None
            ipc='ipc_cm' in pathlib.Path('/proc/net/unix').read_text()
            tree=sp.check_output(['xwininfo','-root','-tree']).decode(errors='replace').lower()
            win='rustdesk' in tree or 'flutter_hbb' in tree
            print(mode,variant,cmd,'live',live,'dart',dart,'x11 window',win,'cm ipc',ipc,'GLArea error','Failed to initialize GLArea' in txt,'loader error',any(x in txt for x in ('undefined symbol','symbol lookup error','version '+chr(96)+'GLIBC','cannot open shared object')))
            if not dart:
                for line in txt.splitlines():
                    if any(x in line for x in ('undefined symbol','symbol lookup error','cannot open shared object','Failed to initialize GLArea','GLIBC_','cannot open display')): print(line[:180])
            observed[(variant,cmd)]=(live,dart,ipc if cmd=='--cm' else win,'undefined symbol: fcntl64' in txt)
        finally:
            try: os.killpg(p.pid,signal.SIGTERM)
            except ProcessLookupError: pass
            p.wait(timeout=5)
            time.sleep(.4)
for extra in ['','-prev','-nightly']:
    for cmd in ['--no-server','--cm']:
        assert observed[('master'+extra,cmd)]==observed[('pr'+extra,cmd)], 'startup regression'
print(mode,'No differences between the baseline and the PR. Compare the individual startup results above.')
PY
python3 -u launch.py X11
export XDG_SESSION_TYPE=wayland WAYLAND_DISPLAY=wayland-test
weston --backend=headless-backend.so --socket=wayland-test --idle-time=0 --use-pixman > weston.log 2>&1 &
sleep 2
if test -S "$XDG_RUNTIME_DIR/$WAYLAND_DISPLAY"; then
   python3 -u launch.py Wayland
else
   tail -6 weston.log
fi
SHELL
xvfb-run -a -s '-screen 0 1280x800x24 +extension GLX' dbus-run-session -- bash launch.sh
