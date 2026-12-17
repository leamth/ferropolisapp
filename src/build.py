# Construit site/index.html à partir de src/template_online.html et des données.
# Usage : python3 src/build.py   (depuis la racine du dépôt)
import json,re,os
R=os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
S=os.path.join(R,'src')
t=open(os.path.join(S,'template_online.html')).read()
d=open(os.path.join(S,'data','data_naq.js')).read()+open(os.path.join(S,'data','data_ara.js')).read()+open(os.path.join(S,'data','tram.js')).read()+open(os.path.join(S,'data','heri.js')).read()+open(os.path.join(S,'data','parcours.js')).read()
ph=json.load(open(os.path.join(S,'data','ph_naq.json')));ph.update(json.load(open(os.path.join(S,'data','ph_ara.json'))))
B='const BASEMAP={img:"carte/fond-naq.webp",cx:0.26655,cy:45.03368,z:7.14,W:1000,H:1280,regions:["NAQ"]};\n'
s=t.replace('/*DATA*/',d+B).replace('/*PHOTOS*/','const PH='+json.dumps(ph,ensure_ascii=False)+';')
s=re.sub(r'<meta name="claude:search"[^>]*>\n?','',s)
open(os.path.join(R,'site','index.html'),'w').write(s)
print('site/index.html construit')
