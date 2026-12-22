"""Install a hash-pinned upstream Go toolchain only in temporary experiment storage."""
import hashlib,json,os,shutil,subprocess,tarfile,tempfile,urllib.request
from pathlib import Path
r=Path(__file__).resolve().parent
w=Path(tempfile.mkdtemp(prefix='vort-go-whole-',dir='/dev/shm'))
(r/'scratch').write_text(str(w)+'\n')
version='go1.27.5'; archive=version+'.linux-amd64.tar.gz'
wanted='174b28eaedab04ef98bf14ee72d24122d14f66fcde618c76028b61d9f88fff91'
with urllib.request.urlopen('https://go.dev/dl/?mode=json',timeout=20) as link:
    catalog=json.load(link)
f=next(x for v in catalog for x in v['files'] if x['filename']==archive and v['version']==version)
assert f['sha256']==wanted
for url in ['https://go.dev/dl/'+archive,'https://dl.google.com/go/'+archive]:
    try:
        with urllib.request.urlopen(url,timeout=30) as source, (w/archive).open('wb') as dst:shutil.copyfileobj(source,dst)
        break
    except OSError as exc:print(str(exc),flush=True)
if not (w/archive).is_file():
    # The official signed Go module proxy publishes the same compiler distribution.
    url='https://proxy.golang.org/golang.org/toolchain/@v/v0.0.1-'+version+'.linux-amd64.zip'
    with urllib.request.urlopen(url,timeout=40) as source,(w/'toolchain.zip').open('wb') as dst:shutil.copyfileobj(source,dst)
    import zipfile
    with zipfile.ZipFile(w/'toolchain.zip') as z:
        z.extractall(w/'module')
        prefix=z.namelist()[0].split('/',2)[:2]
        installation=w/'module'/prefix[0]/prefix[1]
        for i in z.infolist():
            if i.external_attr>>16 & 0o111:(w/'module'/i.filename).chmod(0o755)
        os.symlink(installation,w/'go',target_is_directory=True)
    identity=dict(official_tar=f,module_proxy=url,zip_sha256=hashlib.sha256((w/'toolchain.zip').read_bytes()).hexdigest())
else:
    assert hashlib.sha256((w/archive).read_bytes()).hexdigest()==wanted and (w/archive).stat().st_size==f['size']
    subprocess.run(['tar','-xzf',w/archive,'-C',w],check=True)
    identity=dict(official_tar=f,download=url)
go=w/'go/bin/go'
identity['go_version']=subprocess.check_output([go,'version'],text=True).strip()
(r/'toolchain.json').write_text(json.dumps(identity,indent=2)+'\n')
print(identity['go_version'],flush=True)
