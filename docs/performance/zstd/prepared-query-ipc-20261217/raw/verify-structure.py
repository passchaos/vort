from pathlib import Path
import subprocess,json,hashlib
P=Path(__file__).resolve().parent
R=Path("/tmp/boltha-ipc-lz4-fast.a1yj4C/final/arrow-rs-ipc-compressed-write")
results=[]
with (P/"verification-structure.log").open("w") as log:
 def invoke(cmd):
  cmd=list(map(str,cmd));log.write("$ "+" ".join(cmd)+"\n");log.flush();r=subprocess.run(cmd,text=True,capture_output=True);log.write(r.stdout+r.stderr+f"exit_code={r.returncode}\n");log.flush();results.append({"command":cmd,"exit_code":r.returncode});r.check_returncode()
 for codec,size in [("zstd",24024),("lz4",72712)]:
  for mode in ["before","after"]:
   path=P/f"{mode}.{codec}.stream.arrow"
   invoke(["taskset","-c","0,8",P/mode,"emit",codec,path]);invoke(["taskset","-c","0,8",R,"verify",codec,path]);invoke(["taskset","-c","0,8",R,"wire",codec,path]);assert path.stat().st_size==size
  invoke(["cmp",P/f"before.{codec}.stream.arrow",P/f"after.{codec}.stream.arrow"]);invoke(["cmp",P/f"current453.{codec}.stream.arrow",P/f"before.{codec}.stream.arrow"])
(P/"wire-structure-identities.json").write_text(json.dumps({f"{mode}.{codec}":{"bytes":(P/f"{mode}.{codec}.stream.arrow").stat().st_size,"sha256":hashlib.sha256((P/f"{mode}.{codec}.stream.arrow").read_bytes()).hexdigest()} for mode in ["before","after","current453"] for codec in ["zstd","lz4"]},indent=2)+"\n")
(P/"verification-structure-commands.json").write_text(json.dumps(results,indent=2)+"\n")
print("all full wires/current453/full logical Arrow decode verified",flush=True)
