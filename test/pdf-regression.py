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
# On a failure, keep a PNG preview of the first page of every PDF built so far, so the
# CI artifact shows the failing case without downloading and opening each PDF (#4).
import sys
def previews_on_failure(kind,value,trace):
 for pdf in sorted(out.glob('*.pdf')):
  if not pdf.with_suffix('.png').exists():
   subprocess.run(['pdftoppm','-scale-to','1100','-singlefile','-png',str(pdf),str(pdf.with_suffix(''))],stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL)
 print('Failure previews: '+str(out),file=sys.stderr)
 sys.__excepthook__(kind,value,trace)
sys.excepthook=previews_on_failure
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
print('Explicit colour survives line and page breaks; passage colour resumes after it.',flush=True)

# Reviewer bars and legend colours (#4): the bars sit in the left margin in the reviewer's
# colour, single for reviewed, double for revised, short when changed since review, none on
# owner lines; each legend swatch has the colour of the reviewer it names.
BLUE,GREEN=(0.196,0.471,0.667),(0.125,0.565,0.314)
with pdfplumber.open(out/'legend.pdf') as pdf:
 page=pdf.pages[0]
 rows={}
 for c in page.chars: rows.setdefault(round(c['top']),[]).append(c)
 text_left=min(c['x0'] for c in page.chars)
 def row(start):
  found=[(top,cs) for top,cs in sorted(rows.items()) if start in ''.join(c['text'] for c in cs)]
  assert found,start
  return found[0][0],min(c['x0'] for c in found[0][1])
 def bars(top):
  return [(round(l['x0'],1),round(l['bottom']-l['top'],1),tuple(round(v,3) for v in l['stroking_color'])) for l in page.lines
   if l['x1']<text_left and l['top']<top+8 and l['bottom']>top-1]
 reviewed,revised,changed=bars(row('Readandaccepted')[0]),bars(row('EditedAItext')[0]),bars(row('Thispassagewaschanged')[0])
 assert len(reviewed)==1 and reviewed[0][2]==BLUE and reviewed[0][1]>5,reviewed
 assert len(revised)==2 and {b[2] for b in revised}=={GREEN} and len({b[0] for b in revised})==2,revised
 assert len(changed)==1 and changed[0][2]==BLUE and changed[0][1]<=2.5,changed
 owner=[top for top,cs in rows.items() if ''.join(c['text'] for c in cs)=='Ownertextbetweenpassages.']
 assert len(owner)==3 and not any(bars(top) for top in owner),'bars on owner lines'
 for label,colour in [('Reviewed(singlebar)',BLUE),('Revised(doublebar)',GREEN),('Changedsincereview(shortbar)',BLUE)]:
  top,x=row(label)
  swatch=[r for r in page.rects if r['x1']<=x+0.5 and abs(r['top']-top)<4]
  assert swatch and tuple(round(v,3) for v in swatch[0]['non_stroking_color'])==colour,(label,swatch)
print('Reviewer bars and legend swatches have the reviewer colours and shapes.',flush=True)

# Bibliography source metadata on reference passages (#4): the source comment line changes
# neither glyphs nor counts, with and without citation emphasis.
ref=lambda meta:(r'\documentclass{article}\usepackage[OPT]{authorship}\begin{document}'+'\nOwner text.\n%[*Reference]\n'
 +(r'% authorship-source: {"version":1,"citekey":"x"}'+'\n' if meta else '')
 +r'Quoted reference text with a citation \cite{x}.'+'\n%[/*Reference]\n'+r'\begin{thebibliography}{1}\bibitem{x} A reference.\end{thebibliography}'+'\n'+r'\end{document}')
for opt in ['show','citations']:
 a=run('source-'+opt,ref(True).replace('OPT',opt));b=run('source-'+opt+'-plain',ref(False).replace('OPT',opt))
 assert a[:2]==b[:2],opt
 assert any(e.startswith('*Reference=') for e in a[0][-1].split('|')),a[0]
print('Reference passages with source metadata keep glyphs and counts.',flush=True)

# More document classes (#4): two-column article, elsarticle and report with twoside. Review
# metadata must not move glyphs or counts, and the full-width summary must span the text
# width, on a fresh single-column page in two-column documents.
def text_width(log):
 return float(re.search(r'authorship-test-textwidth=([\d.]+)pt',log).group(1))*72/72.27   # TeX pt to PDF bp
def left_margin(name):
 with pdfplumber.open(out/(name+'.pdf')) as pdf: return min(c['x0'] for c in pdf.pages[0].chars if c['size']>=9)
for cls,opts in [('article','twocolumn'),('elsarticle','preprint'),('report','twoside')]:
 name=cls+'-'+opts
 variant=source.replace(r'\documentclass{article}',r'\documentclass[%s]{%s}'%(opts,cls)).replace(r'\begin{document}',r'\AtBeginDocument{\typeout{authorship-test-textwidth=\the\textwidth}}\begin{document}')
 body=variant.replace(r'\AuthorshipSummary','')
 a=run(name,body);b=run(name+'-plain','\n'.join(l for l in body.split('\n') if not l.startswith('% authorship-review:')))
 assert a[:2]==b[:2],name
 assert 'changed since reviewed' in a[2],name
 full=run(name+'-fullwidth',variant.replace(r'\AuthorshipSummary',r'\AuthorshipSummaryFullWidth'))
 width=text_width(full[2])
 with pdfplumber.open(out/(name+'-fullwidth.pdf')) as pdf:
  pages=[(i,pg) for i,pg in enumerate(pdf.pages) if 'Authorship summary' in (pg.extract_text() or '')]
  assert pages,name
  i,page=pages[-1]
  rows={}
  for c in page.chars: rows.setdefault(round(c['top']),[]).append(c)
  header=[cs for cs in rows.values() if ''.join(c['text'] for c in cs).startswith('AuthorCharacters')]
  assert header,name
  x0,x1=min(c['x0'] for c in header[0]),max(c['x1'] for c in header[0])
  assert abs((x1-x0)-width)<1,(name,x0,x1,width)
  if opts=='twocolumn': assert i>0 and abs(x0-left_margin(name))<0.5,(name,i,x0)   # fresh page, full width from the left margin
# Cited-venue table (ADR-0023) on the BibTeX fixture shared with test/venues.test.js: same
# numbers as the editor, first-run placeholder, attribution counts unchanged, nothing under
# hide or pdfLaTeX, and a long two-column list breaks across pages without overfull boxes.
if not shutil.which('bibtex'): raise SystemExit('Required tool missing: bibtex')
vdir=out/'venues';shutil.copytree(root/'test/venues',vdir)
for n in ['authorship.sty','authorship.lua']:shutil.copyfile(root/'latex'/n,vdir/n)
vmain=(vdir/'main.tex').read_text()
def vrun(name,text,engine='lualatex',first=None):
 (vdir/(name+'.tex')).write_text(text)
 for i,step in enumerate([engine,'bibtex',engine,engine]):
  cmd=[step,name] if step=='bibtex' else [step,'-interaction=nonstopmode','-halt-on-error',name+'.tex']
  p=subprocess.run(cmd,cwd=vdir,env=env,stdout=subprocess.PIPE,stderr=subprocess.STDOUT,timeout=120)
  (vdir/(name+'-build-%d.txt'%i)).write_bytes(p.stdout)
  if p.returncode and step!='bibtex':raise RuntimeError(p.stdout.decode()[-4000:])
  if i==0 and first: first(name)
 log=(vdir/(name+'.log')).read_text();assert 'Overfull' not in log,name
 counts=re.findall(r'\\AuthorshipSetSummary\{([^}]+)\}',(vdir/(name+'.aux')).read_text())
 with pdfplumber.open(vdir/(name+'.pdf')) as pdf: lines=[l for pg in pdf.pages for l in (pg.extract_text() or '').split('\n')]
 return counts,lines,log
def placeholder(name):
 with pdfplumber.open(vdir/(name+'.pdf')) as pdf: assert 'Cited venues appear after the next run' in ''.join(pg.extract_text() or '' for pg in pdf.pages),name
counts,lines,log=vrun('venues',vmain,first=placeholder)
def row(start): return [l for l in lines if l.startswith(start)]
assert row('Building and Environment 4 28.6') and '50.0' in row('Building and Environment 4')[0] and row('Building and Environment 4')[0].endswith('2024'),row('Building and Environment')
for expected in ['Journals (8)','Proceedings and chapters (2)','Books, standards and other (4)','Energy and Buildings 2 14.3','Journal of Building Engineering 2 14.3',
                 'Proceedings of Building Simulation 2023 2 14.3','International Organization for Standardization 2 14.3','Springer 1 7.1','No venue given 1 7.1','Not in the bibliography: ghost']:
 assert row(expected),expected
assert any(l.startswith('Rank among cited journals') and '1' in l and '3' in l for l in lines),lines
assert 'cited venues: not in the bibliography: ghost' in log
without=vrun('venues-without',vmain.replace(r'\AuthorshipVenues[Building and Environment]',''))
assert counts and counts==without[0],(counts,without[0])
for name,engine,text in [('venues-hide','lualatex',vmain.replace(r'\usepackage{authorship}',r'\usepackage[hide]{authorship}')),('venues-pdf','pdflatex',vmain)]:
 assert not any('Cited venues' in l or 'Journals (' in l for l in vrun(name,text,engine)[1]),name
with open(vdir/'long.bib','w') as f:
 for i in range(160): f.write('@article{k%d, author={A. B}, title={T}, journal={Journal of Very Long Name Number %d on Building Physics and Energy Systems}, year=%d}\n'%(i,i%120,2000+i%27))
_,lines,_=vrun('venues-long','\n'.join([r'\documentclass[twocolumn]{article}',r'\usepackage{authorship}',r'\begin{document}','Text \\nocite{*}.',r'\bibliographystyle{plain}',r'\bibliography{long}',
 r'\AuthorshipVenues[Journal of Very Long Name Number 3 on Building Physics and Energy Systems]',r'\end{document}','']))
joined=' '.join(lines)   # two-column extraction merges lines across columns
assert 'Journals (160)' in joined and joined.count('Journal of Very')>=121,lines[-20:]   # 120 rows plus the target
subprocess.run(['pdftoppm','-scale-to','1100','-singlefile','-f','3','-png',str(vdir/'venues.pdf'),str(out/'venues')],check=True,stdout=subprocess.DEVNULL,stderr=subprocess.PIPE)
print('Cited venues: editor numbers, placeholder, unchanged counts, hide/pdfLaTeX silent, long two-column list.',flush=True)
print('Two-column article, elsarticle and two-sided report: geometry, counts and full-width summary width; all PDF checks passed.')
