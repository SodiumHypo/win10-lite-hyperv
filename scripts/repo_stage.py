# Stage curated public-repo content (no binaries, no internal instructions, no transcripts).
import os
import shutil

SRC = os.path.normpath(os.path.join(os.path.dirname(os.path.abspath(__file__)), '..'))
DST = os.path.join(SRC, 'work', 'repo_stage')

if os.path.exists(DST):
    shutil.rmtree(DST)
os.makedirs(DST)


def copytree(rel, dst_rel=None, skip_ext=('.txt',), skip_names=()):
    s = os.path.join(SRC, rel)
    d = os.path.join(DST, dst_rel or rel)
    for root, dirs, files in os.walk(s):
        dirs[:] = [x for x in dirs if x not in ('__pycache__',)]
        for f in files:
            if f.endswith(skip_ext) or f in skip_names:
                continue
            rp = os.path.relpath(os.path.join(root, f), s)
            tp = os.path.join(d, rp)
            os.makedirs(os.path.dirname(tp), exist_ok=True)
            shutil.copy2(os.path.join(root, f), tp)


# full pipeline scripts (keep .ps1/.py/.cs/.md; drop *_out.txt logs)
copytree('scripts', skip_ext=('_out.txt',))
# curated docs
os.makedirs(os.path.join(DST, 'docs', 'build'), exist_ok=True)
shutil.copy2(os.path.join(SRC, 'work', 'out', 'ISO_DELIVERY.md'), os.path.join(DST, 'docs', 'ISO_DELIVERY.md'))
shutil.copy2(os.path.join(SRC, 'work', 'stageA_rootcause.md'), os.path.join(DST, 'docs', 'stageA_rootcause.md'))
for f in ('README.md', 'BUILD.json', 'verify_final2.json'):
    shutil.copy2(os.path.join(SRC, 'work', 'out', f), os.path.join(DST, 'docs', 'build', f))
# IS acceptance record (final run)
shutil.copy2(os.path.join(SRC, 'work', 'is_test_20261208.txt'), os.path.join(DST, 'docs', 'is_test_2026-12-08.md'))
shutil.copy2(os.path.join(SRC, 'work', 'repo_stage_LICENSE.txt'), os.path.join(DST, 'LICENSE'))
with open(os.path.join(DST, '.gitignore'), 'w', encoding='utf-8') as f:
    f.write('# binaries never belong in git (GitHub 100MB/file limit); rebuild via scripts/iso/rebuild.ps1\n'
            '*.wim\n*.esd\n*.iso\n*.vhdx\n*.avhdx\n*.hiv\n*.raw\n*.evtx\n'
            'images/\nwork/\n__pycache__/\n*_out.txt\n')
print('staged at', DST)
for root, dirs, files in os.walk(DST):
    dirs[:] = [x for x in dirs if x != '.git']
    lvl = root.replace(DST, '').count(os.sep)
    if lvl <= 1:
        print(' ' * lvl + os.path.basename(root) + '/', len(files), 'files')
