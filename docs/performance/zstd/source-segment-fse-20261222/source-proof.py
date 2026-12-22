"""Archive the Git commit/tree identities and the original bytes needed to verify the patch offline."""
import hashlib
import io
import json
from pathlib import Path
import subprocess
import tarfile

ROOT=Path(__file__).resolve().parent
REV='f48ce57ea4dc59a4d22bde23fb50b1183c8e4dc8'
def git(*args):
    return subprocess.check_output(['git','-C',str(ROOT.parents[3]),*args])
def save(tar,name,data):
    m=tarfile.TarInfo(name);m.size=len(data);m.mode=0o644
    tar.addfile(m,io.BytesIO(data))
if __name__=='__main__':
    ids=json.loads((ROOT/'candidate-identity.json').read_text())
    with tarfile.open(ROOT/'source-proof.tar.xz','w:xz',preset=3) as t:
        save(t,'commit',git('cat-file','commit',REV))
        save(t,'root.tree',git('cat-file','tree',REV+'^{tree}'))
        save(t,'tools.tree',git('cat-file','tree',REV+':tools'))
        save(t,'src.ls-tree',git('ls-tree','-rz',REV,'--','src'))
        for f in ids['changed_files']:
            trial=subprocess.run(['git','-C',str(ROOT.parents[3]),'cat-file','-p',REV+':'+f],capture_output=True)
            if trial.returncode:
                assert f=='src/zstd/source/compressed_block/short_copy_shape.zig'
            else:save(t,'preimages/'+f,trial.stdout)
