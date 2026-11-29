"""Compile isolated fixtures; retain logs, PDFs and previews for diagnosis."""
import pathlib, tempfile, subprocess, shutil, os, re, hashlib, json
import pdfplumber
import argparse
parser=argparse.ArgumentParser()
parser.add_argument('--output',type=pathlib.Path)
args=parser.parse_args()
root=pathlib.Path(__file__).resolve().parents[1]
out=args.output.resolve() if args.output else pathlib.Path(tempfile.mkdtemp(prefix='authorship-pdf-'))
out.mkdir(parents=True,exist_ok=True)
if any(out.iterdir()): raise SystemExit('Use an empty output directory to preserve prior results.')
print('PDF artifacts: '+str(out),flush=True)
for tool in ['lualatex','pdflatex','pdftoppm']:
 if not shutil.which(tool): raise SystemExit('Required tool missing: '+tool)
for n in ['authorship.sty','authorship.lua']:shutil.copyfile(root/'latex'/n,out/n)
env=os.environ.copy();cache=out/'tex-cache';cache.mkdir()
env.update(TEXMFCACHE=str(cache),TEXMFVAR=str(cache))
source=(root/'test/reviews.tex').read_text()
def run(name,text,engine='lualatex',runs=3):
 (out/(name+'.tex')).write_text(text)
 for _ in range(runs):
  p=subprocess.run([engine,'-interaction=nonstopmode','-halt-on-error',name+'.tex'],cwd=out,env=env,stdout=subprocess.PIPE,stderr=subprocess.STDOUT,timeout=120)
  (out/(name+'-build.txt')).write_bytes(p.stdout)
  if p.returncode:raise RuntimeError(p.stdout.decode()[-4000:])
 log=(out/(name+'.log')).read_text();assert 'Overfull' not in log,name
 aux=(out/(name+'.aux')).read_text();counts=re.findall(r'\\AuthorshipSetSummary\{([^}]+)\}',aux)
 with pdfplumber.open(out/(name+'.pdf')) as pdf:
  chars=[(number,c['text'],round(c['x0'],3),round(c['top'],3)) for number,page in enumerate(pdf.pages) for c in page.chars]
  assert chars, 'No glyphs extracted: '+name
 return counts,chars,log
STATES=['unreviewed','reviewed','revised','changed']
def progress(name):
 found=re.findall(r'\\AuthorshipSetReviewProgress\{([^}]+)\}',(out/(name+'.aux')).read_text())
 assert found,'Missing review progress: '+name
 return {k:int(v) for k,v in (part.split('=') for part in found[-1].split('|'))}
def ai_words(counts): return sum(int(e.rsplit(',',1)[1]) for e in counts[-1].split('|') if e.startswith('&'))
def pdf_text(name):
 with pdfplumber.open(out/(name+'.pdf')) as pdf: return ''.join(p.extract_text() for p in pdf.pages)
for mode in ['show','citations','gradient','natbib','hide','pdf','nopackage']:
 text=source.replace(r'\ReviewOptions{citations}',r'\ReviewOptions{'+('citations' if mode in ['natbib','pdf'] else mode)+'}')
 if mode=='natbib':text=text.replace(r'\begin{document}',r'\usepackage{natbib}'+'\n'+r'\begin{document}').replace(r'\cite{x}',r'\citep{x}').replace(r'\bibitem{x}',r'\bibitem[Example(2024)]{x}')
 if mode=='nopackage':
  text=re.sub(r'\\usepackage\[[^\n]+\]\{authorship\}\n','',text)
  text=re.sub(r'\\AuthorshipOwner\{[^}]*\}\n','',text)
 # omit the explicit summary here to compare text geometry, test legend separately
 text=text.replace(r'\AuthorshipSummary','')
 plain='\n'.join(l for l in text.split('\n') if not l.startswith('% authorship-review:'))
 engine='pdflatex' if mode=='pdf' else 'lualatex'
 a=run(mode+'-review',text,engine);b=run(mode+'-plain',plain,engine)
 assert a[:2]==b[:2],mode
 if mode not in ['hide','pdf','nopackage']:assert a[0], 'Missing attribution counts: '+mode
 if mode not in ['hide','pdf','nopackage']:assert 'changed since reviewed' in a[2],mode
 print(mode+': identical attribution counts and glyph positions',flush=True)
 if mode in ['citations','hide','gradient']:
  subprocess.run(['pdftoppm','-scale-to','1100','-singlefile','-png',str(out/(mode+'-review.pdf')),str(out/mode)],check=True,stdout=subprocess.DEVNULL,stderr=subprocess.PIPE)
a=run('legend',source);b=run('legend-plain','\n'.join(l for l in source.split('\n') if not l.startswith('% authorship-review:')))
assert a[0]==b[0]
with pdfplumber.open(out/'legend.pdf') as pdf: text=''.join(p.extract_text() for p in pdf.pages)
assert all(t in text for t in ['Reviewed (single bar)','Revised (double bar)','Changed since review','Balázs','Anna'])
subprocess.run(['pdftoppm','-scale-to','1100','-singlefile','-png',str(out/'legend.pdf'),str(out/'legend')],check=True,stdout=subprocess.DEVNULL,stderr=subprocess.PIPE)
# Review progress (ADR-0021): every state occurs, states add up to the AI-origin words,
# and documents without review metadata keep their summary unless asked explicitly.
p=progress('legend');assert p['reviews']==3 and p['unreviewed']==0 and min(p[s] for s in STATES[1:])>0,p
assert sum(p[s] for s in STATES)==ai_words(a[0]),p
assert 'AI review progress (typeset words)' in text and 'Revised, unchanged since review' in text
q=progress('legend-plain');assert q['reviews']==0 and q['unreviewed']==ai_words(b[0]),q
assert 'AI review progress' not in pdf_text('legend-plain')
run('progress-explicit','\n'.join(l for l in source.split('\n') if not l.startswith('% authorship-review:')).replace(r'\AuthorshipSummary',r'\AuthorshipReviewProgress'))
assert 'AI review progress (typeset words)' in pdf_text('progress-explicit')
print('Review progress states reconcile with AI-origin words; opt-in table only with reviews or explicit command.',flush=True)
# A long multi-page passage, including a nested passage and a float.
body='\n\n'.join(['Long reviewed passage with text for checking page breaks. '*50]*5)
body+='\n%[&AI: Claude]\nNested AI text.\n%[/&AI: Claude]\n'+r'\begin{figure}[t]\centering Floating reviewed text.\caption{Reviewed caption.}\end{figure}'
r={'version':1,'status':'revised','by':'Anna','color':'#209050','hash':hashlib.sha256(('&AI: ChatGPT\n'+body).encode()).hexdigest()}
sub='%[&AI: ChatGPT]\n% authorship-review: '+json.dumps(r)+'\n'+body+'\n%[/&AI: ChatGPT]\n'
(out/'chapter.tex').write_text(sub)
main=r'\documentclass{article}\usepackage{authorship}\begin{document}\input{chapter}\end{document}'
a=run('multipage',main);assert 'changed since' not in a[2]
p=progress('multipage');assert p['unreviewed']==3 and p['revised']==ai_words(a[0])-3 and p['reviewed']==p['changed']==0,p  # nested passage keeps its own state
(out/'chapter.tex').write_text('\n'.join(l for l in sub.split('\n') if not l.startswith('% authorship-review:')))
b=run('multipage-plain',main);assert a[:2]==b[:2]
print('Legend excluded from counts; included-file/multi-page/nested/float geometry and counts match.',flush=True)
full=run('fullwidth',source.replace(r'\AuthorshipSummary',r'\AuthorshipSummaryFullWidth'))
assert 'AI review progress (typeset words)' in pdf_text('fullwidth')
assert full[0]==run('fullwidth-plain', '\n'.join(l for l in source.replace(r'\AuthorshipSummary',r'\AuthorshipSummaryFullWidth').split('\n') if not l.startswith('% authorship-review:')))[0]
print('Full-width summary counts match.',flush=True)
# First-run placeholders stay out of the counts (#23): after two runs the table already shows
# the counts of the second run. Without citations, so no unresolved [?] changes the words.
nocite=source.replace(r'\cite{x}','')
two=run('two-runs',nocite,runs=2)
table={m[0]:(int(m[1]),int(m[2])) for m in re.findall(r'^(Example Owner|ChatGPT|Total) ([\d,]+) [\d.]+ ?% ([\d,]+) [\d.]+ ?%$',pdf_text('two-runs').replace('AI: ChatGPT','ChatGPT'),re.M)}
final={('Example Owner' if k=='Mine' else k.split(': ',1)[1]):(int(c),int(w)) for k,c,w in (re.match(r'^(.*)=(\d+),(\d+)$',e).groups() for e in two[0][-1].split('|'))}
assert table and all(table[k]==v for k,v in final.items()),(table,final)
print('Two runs give the final summary table.',flush=True)
# Localised labels (#14, ADR-0022): every label can be set, the counts stay the same,
# and an unknown key only warns.
HU={'author':'Szerző','characters':'Karakterek','words':'Szavak','total':'Összesen',
 'progress':'MI-ellenőrzés','unreviewed':'Ellenőrizetlen','reviewed':'Ellenőrzött',
 'revised':'Átdolgozott','changed':'Ellenőrzés óta változott','aitotal':'MI-eredetű összesen',
 'legend':'Ellenőrzők','legendreviewed':'Ellenőrizte','legendrevised':'Átdolgozta',
 'legendchanged':'Változott, ellenőrizte'}
labels=''.join(r'\AuthorshipLabel{%s}{%s}'%kv+'\n' for kv in HU.items())+r'\AuthorshipLabel{nosuchlabel}{x}'+'\n'
hu=run('labels',source.replace(r'\begin{document}',labels+r'\begin{document}'))
assert hu[0]==run('labels-en',source)[0]
assert "Unknown summary label 'nosuchlabel'" in hu[2].replace('\n','')
t=pdf_text('labels')
assert all(v in t for v in HU.values()),[v for v in HU.values() if v not in t]
assert not any(w in t for w in ['Characters','Total','Unreviewed','AI review legend']),t
print('Localised labels replace every English label; counts unchanged.',flush=True)
# Explicit colour inside a passage keeps its colour on every line and across a page
# break (#5), in solid and gradient mode; the passage colour comes back after it.
blue=' '.join('blue%d'%i for i in range(700));red=' '.join('red%d'%i for i in range(40))
for opt in ['','gradient']:
 fixture=(r'\documentclass{article}\usepackage{xcolor}\usepackage[%s]{authorship}\sloppy\begin{document}'%opt+'\n%[&AI: Claude]\n'
  +r'Passage text before. \textcolor{blue}{'+blue+'} Passage text after.\n\n'+r'\textcolor[rgb]{1,0,0}{'+red+'} Passage again.\n%[/&AI: Claude]\nOwner text.\n'+r'\end{document}')
 run('textcolor-'+(opt or 'solid'),fixture)
 with pdfplumber.open(out/('textcolor-'+(opt or 'solid')+'.pdf')) as pdf:
  assert len(pdf.pages)>1
  # colours of the glyphs of each word (a gradient gives one word several colours)
  words=[(w['text'],{tuple(c['non_stroking_color']) for c in page.chars if w['x0']-0.01<=c['x0']<w['x1'] and abs(c['top']-w['top'])<1})
   for page in pdf.pages for w in page.extract_words(x_tolerance=1)]
 colour=lambda prefix:set().union(*[c for t,c in words if t.startswith(prefix)])
 assert colour('blue')=={(0,0,1)} and colour('red')=={(1,0,0)},(opt,colour('blue'),colour('red'))
 passage=colour('Passage')|colour('before')|colour('after')|colour('again')
 assert passage and all(c not in [(0,),(0,0,1),(1,0,0)] for c in passage),(opt,passage)
 assert colour('Owner')=={(0,)},(opt,colour('Owner'))
print('Explicit colour survives line and page breaks; passage colour resumes after it; all PDF checks passed.')
