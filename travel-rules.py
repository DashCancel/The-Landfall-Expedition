"""Turns the travel rules document (exported as Markdown) into travel-rules.html, which the Map page shows.
Usage: python3 travel-rules.py exported.md
The document is the only source. Don't edit travel-rules.html by hand."""
import html, os, re, sys

def inline(t):
    keep = []
    t = re.sub(r'\\([\\`*_{}\[\]()#+.!|<>~-])', lambda m: keep.append(m[1]) or f'\0{len(keep)-1}\0', t)
    t = html.escape(t, quote=True)
    t = re.sub(r'\[([^\]]+)\]\((https?://[^)\s]+)\)', r'<a href="\2" target="_blank" rel="noopener">\1</a>', t)
    t = re.sub(r'\*\*(.+?)\*\*', r'<b>\1</b>', t)
    t = re.sub(r'\*(.+?)\*', r'<i>\1</i>', t)
    return re.sub('\0(\\d+)\0', lambda m: html.escape(keep[int(m[1])]), t)

def cells(line):
    return [c.strip() for c in re.split(r'(?<!\\)\|', line.strip()[1:-1])]

def convert(md):
    lines = md.replace('\r', '').split('\n')
    if not lines[0].startswith('# Travel rules') or sum(l.startswith('## ') for l in lines) < 3:
        sys.exit('This does not look like the travel rules document. Nothing was changed.')
    while not lines[0].startswith('## '): lines.pop(0)          # title, date and author stay in the document
    out, i, first = [], 0, True
    while i < len(lines):
        l = lines[i]
        if not l.strip(): i += 1; continue
        if l.startswith('## '):
            out.append(('' if first else '</div></details>\n') + f'<details{" open" if first else ""}><summary>{inline(l[3:])}</summary><div>')
            first = False; i += 1
        elif re.match(r'#{3,6} ', l): out.append(f'<h4>{inline(l.split(" ", 1)[1])}</h4>'); i += 1
        elif l.startswith('|'):
            rows = []
            while i < len(lines) and lines[i].startswith('|'): rows.append(cells(lines[i])); i += 1
            out.append('<div class="scroll"><table><thead><tr>' + ''.join(f'<th scope="col">{inline(c)}</th>' for c in rows[0]) + '</tr></thead><tbody>'
                + ''.join('<tr>' + ''.join(f'<td>{inline(c)}</td>' for c in r) + '</tr>' for r in rows[2:]) + '</tbody></table></div>')
        elif re.match(r'\s*([-*]|\d+\.) ', l):
            stack, last = [], None
            while i < len(lines):
                m = re.match(r'(\s*)([-*]|\d+\.) (.*)', lines[i])
                if not m:
                    if lines[i].strip() and lines[i][0] == ' ' and stack: out.append('<br>' + inline(lines[i].strip())); i += 1; continue
                    if not lines[i].strip() and i + 1 < len(lines) and re.match(r'\s+\S', lines[i + 1]): i += 1; continue
                    break
                d, tag = len(m[1]), 'ol' if m[2][0].isdigit() else 'ul'
                while stack and stack[-1][0] > d: out.append(f'</li></{stack.pop()[1]}>')
                if stack and stack[-1][0] == d: out.append('</li>')
                else: stack.append((d, tag)); out.append(f'<{tag}>')
                out.append('<li>' + inline(m[3])); i += 1
            while stack: out.append(f'</li></{stack.pop()[1]}>')
        else: out.append(f'<p>{inline(l.strip())}</p>'); i += 1
    return '\n'.join(out) + '</div></details>\n'

if __name__ == '__main__':
    new = convert(open(sys.argv[1], encoding='utf-8').read())
    path = os.path.join(os.path.dirname(os.path.abspath(__file__)), 'travel-rules.html')
    old = open(path, encoding='utf-8').read() if os.path.exists(path) else ''
    if new == old: print('SAME')
    else: open(path, 'w', encoding='utf-8').write(new); print('CHANGED')
