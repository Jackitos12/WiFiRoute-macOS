from pathlib import Path
from datetime import datetime
from zoneinfo import ZoneInfo
import hashlib,json,os,plistlib,re,sys
info=Path("Info.plist")
history=Path("History.json")
data=plistlib.loads(info.read_bytes())
h=hashlib.sha256()
for path in sorted([*Path(".").glob("*.swift"),*Path(".").glob("*.sh"),Path("release.py"),*Path("Orbit.icon").rglob("*")]):
    if path.is_file() and not path.name.startswith("."):
        h.update(str(path).encode()+b"\0"+path.read_bytes())
h.update(plistlib.dumps({k:v for k,v in data.items() if k not in ("CFBundleVersion","CFBundleShortVersionString")}))
rows=json.loads(history.read_text())
if rows[0].get("hash")!=h.hexdigest():
    note=sys.argv[2].strip()
    if not note: sys.exit("Укажите описание изменения вторым аргументом build.sh")
    major,minor,patch=map(int,rows[0]["version"].split("."))
    version=os.environ.get("WIFIROUTE_VERSION", f"{major}.{minor}.{patch+1}")
    if not re.fullmatch(r"(0|[1-9][0-9]*)(?:\.(0|[1-9][0-9]*)){2}", version) or tuple(map(int,version.split("."))) <= (major,minor,patch):
        sys.exit("Задайте новую версию в формате X.Y.Z")
    rows.insert(0,dict(version=version,build=rows[0]["build"]+1,date=datetime.now(ZoneInfo("Europe/Moscow")).strftime("%d.%m.%Y %H:%M"),note=note,hash=h.hexdigest()))
data["CFBundleShortVersionString"]=rows[0]["version"]
data["CFBundleVersion"]=str(rows[0]["build"])
out=Path(sys.argv[1])
label=data["CFBundleIdentifier"]+".recovery"
daemons=out/"Library/LaunchDaemons"
daemons.mkdir(parents=True,exist_ok=True)
(daemons/(label+".plist")).write_bytes(plistlib.dumps({
    "Label":label,
    "BundleProgram":"Contents/MacOS/WiFiRoute",
    "ProgramArguments":["WiFiRoute","--recovery-service"],
    "MachServices":{label:True}
}))
(out/"Info.plist").write_bytes(plistlib.dumps(data))
(out/"Resources/History.json").write_text(json.dumps(rows,ensure_ascii=False,indent=2)+"\n")
