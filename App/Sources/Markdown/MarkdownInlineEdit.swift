import Foundation

/// Editing straight in the preview. The page itself runs no scripts; the app runs this small library inside it to turn the
/// text you changed back into Markdown, one block at a time, and writes just that block's lines into the file.
enum MarkdownInlineEdit {
    /// Installed once per page load as `window.__md`.
    static let library = #"""
    (function(){
    var doc=document.getElementById('doc');
    function esc(s){var o='';for(var i=0;i<s.length;i++){var c=s[i],p=i>0?s[i-1]:' ',n=i<s.length-1?s[i+1]:' ';
      if(c==='\\'||c==='`'||c==='['||c===']')o+='\\'+c;
      else if(c==='*'&&(!/\s/.test(n)||!/\s/.test(p)))o+='\\*';
      else if(c==='_'&&!(/\s/.test(p)&&/\s/.test(n))&&(!/[A-Za-z0-9]/.test(p)||!/[A-Za-z0-9]/.test(n)))o+='\\_';
      else if(c==='~'&&(n==='~'||p==='~'))o+='\\~';
      else if(c==='<'&&/[A-Za-z\/!]/.test(n))o+='\\<';
      else if(c==='&'&&/^&#?[A-Za-z0-9]+;/.test(s.slice(i)))o+='\\&';
      else o+=c;}return o}
    function wrap(s,m){if(!s.trim())return s;var lead=s.match(/^\s*/)[0],trail=s.match(/\s*$/)[0];return lead+m+s.trim()+m+trail}
    function code(s){var m=s.match(/`+/g)||[];var len=1;m.forEach(function(x){if(x.length>=len)len=x.length+1});var f=Array(len+1).join('`');return f+(/^`|`$/.test(s)?' '+s+' ':s)+f}
    function node(k){
      if(k.nodeType===3){var v=k.nodeValue.replace(/\u00a0/g,' ').replace(/\n/g,' ');if(k.previousSibling&&k.previousSibling.tagName==='BR')v=v.replace(/^\s+/,'');return esc(v)}
      if(k.nodeType!==1)return '';
      var t=k.tagName;
      if(t==='BR')return '\\\n';
      if(t==='INPUT')return '';
      if(t==='SPAN'&&k.hasAttribute('data-md'))return k.getAttribute('data-md');
      var inner=inl(k);
      if(t==='B'||t==='STRONG')return wrap(inner,'**');
      if(t==='I'||t==='EM')return wrap(inner,'*');
      if(t==='DEL'||t==='S'||t==='STRIKE')return wrap(inner,'~~');
      if(t==='CODE')return code(k.textContent);
      if(t==='A'){var h=k.getAttribute('href');if(!h)return inner;
        return '['+inner+']('+h.replace(/ /g,'%20').replace(/\)/g,'%29')+(k.getAttribute('title')?' "'+k.getAttribute('title').replace(/"/g,'\\"')+'"':'')+')'}
      if(t==='IMG')return '!['+esc(k.getAttribute('alt')||'')+']('+(k.getAttribute('data-src')||k.getAttribute('src')||'')+')';
      if(t==='KBD'||t==='SUB'||t==='SUP'||t==='MARK'||t==='U'){var g=t.toLowerCase();return '<'+g+'>'+inner+'</'+g+'>'}
      return inner}
    function inl(n){var o='';for(var k=n.firstChild;k;k=k.nextSibling)o+=node(k);return o}
    function lineEsc(s){return s.split('\n').map(function(l){return l.replace(/^(\s*)(#{1,6}(?=\s|$)|>|[-+*](?=\s)|---+$|===+$)/,'$1\\$2').replace(/^(\s*\d+)([.)])(?=\s)/,'$1\\$2')}).join('\n')}
    function indent(s,w){var pad=Array(w+1).join(' ');return s.split('\n').map(function(l,i){return i===0||l===''?l:pad+l}).join('\n')}
    function list(el){
      var ordered=el.tagName==='OL',n=ordered?(parseInt(el.getAttribute('start'))||1):0,items=[],loose=false;
      for(var li=el.firstElementChild;li;li=li.nextElementSibling){
        if(li.tagName!=='LI')continue;
        var prefix=ordered?(n++)+'. ':'- ',task='',cb=null;
        for(var c=li.firstElementChild;c;c=c.nextElementSibling)if(c.tagName==='INPUT'&&c.type==='checkbox'){cb=c;break}
        if(cb)task=cb.checked?'[x] ':'[ ] ';
        var parts=[],buf='';
        for(var k=li.firstChild;k;k=k.nextSibling){
          if(k.nodeType===1&&(k.tagName==='UL'||k.tagName==='OL')){if(buf.trim()){parts.push(lineEsc(buf.trim()));buf=''}parts.push(list(k))}
          else if(k.nodeType===1&&(k.tagName==='P'||k.tagName==='DIV')){loose=loose||k.tagName==='P';if(buf.trim()){parts.push(lineEsc(buf.trim()));buf=''}var s=lineEsc(inl(k).trim());if(s)parts.push(s)}
          else buf+=node(k)}
        if(buf.trim())parts.push(lineEsc(buf.trim()));
        items.push(prefix+task+indent(parts.join(loose?'\n\n':'\n'),prefix.length))}
      return items.join(loose?'\n\n':'\n')}
    function quote(el){
      var parts=[],buf='';
      for(var k=el.firstChild;k;k=k.nextSibling){
        if(k.nodeType===1&&/^(P|UL|OL|H[1-6]|BLOCKQUOTE|DIV)$/.test(k.tagName)){if(buf.trim()){parts.push(lineEsc(buf.trim()));buf=''}var s=blk(k);if(s)parts.push(s)}
        else buf+=node(k)}
      if(buf.trim())parts.push(lineEsc(buf.trim()));
      return parts.join('\n\n').split('\n').map(function(l){return l?'> '+l:'>'}).join('\n')}
    function fence(el){
      var pre=el.querySelector('pre'),text=(pre?pre.textContent:'').replace(/\n$/,''),lang=el.getAttribute('data-lang')||'';
      var m=text.match(/`{3,}/g)||[],len=3;m.forEach(function(x){if(x.length>=len)len=x.length+1});var f=Array(len+1).join('`');
      return f+lang+'\n'+text+'\n'+f}
    function table(el){
      var rows=[].slice.call(el.querySelectorAll('tr'));if(!rows.length)return '';
      function cell(c){return inl(c).replace(/\\\n/g,' ').replace(/\n/g,' ').replace(/\|/g,'\\|').trim()}
      function row(r){return '| '+[].slice.call(r.children).map(cell).join(' | ')+' |'}
      var head=rows[0],aligns=[].slice.call(head.children).map(function(c){var a=c.style.textAlign;return a==='center'?':-:':a==='right'?'--:':a==='left'?':--':'---'});
      return [row(head),'| '+aligns.join(' | ')+' |'].concat(rows.slice(1).map(row)).join('\n')}
    function blk(el){
      var t=el.tagName;
      if(/^H[1-6]$/.test(t))return Array(+t[1]+1).join('#')+' '+inl(el).replace(/\\\n/g,' ').trim();
      if(t==='UL'||t==='OL')return list(el);
      if(t==='BLOCKQUOTE')return quote(el);
      if(t==='HR')return '---';
      if(t==='DIV'&&el.classList.contains('code'))return fence(el);
      if(t==='DIV'&&el.classList.contains('table-wrap'))return table(el);
      return lineEsc(inl(el).trim())}
    function fixed(el){return el.tagName==='HR'||el.classList.contains('html')||el.classList.contains('alert')}
    function kids(){return [].slice.call(doc.children).filter(function(e){return !e.classList.contains('props')})}
    function counts(el){return fixed(el)||blk(el)!==''}
    function stamp(){kids().forEach(function(el){el.setAttribute('data-m',el.hasAttribute('data-l')?(fixed(el)?'':blk(el)):'')})}
    function enable(){
      doc.setAttribute('contenteditable','true');doc.setAttribute('spellcheck','false');
      try{document.execCommand('defaultParagraphSeparator',false,'p')}catch(e){}
      [].slice.call(doc.querySelectorAll('.props,.html,.alert,hr,.blocked-img')).forEach(function(e){e.setAttribute('contenteditable','false')});
      [].slice.call(doc.querySelectorAll('pre')).forEach(function(e){e.setAttribute('contenteditable','plaintext-only')});
      stamp()}
    function poll(){
      var sel=window.getSelection();if(!sel||!sel.anchorNode)return null;
      var n=sel.anchorNode;if(!doc.contains(n)||n===doc)return null;
      var el=n.nodeType===1?n:n.parentElement;
      while(el&&el.parentElement!==doc)el=el.parentElement;
      if(!el||el.classList.contains('props')||fixed(el))return null;
      var a=el,b=el;
      while(!a.hasAttribute('data-l')&&a.previousElementSibling&&!a.previousElementSibling.classList.contains('props'))a=a.previousElementSibling;
      while(b.nextElementSibling&&!b.nextElementSibling.hasAttribute('data-l'))b=b.nextElementSibling;
      var region=[];for(var e=a;e;e=e.nextElementSibling){region.push(e);if(e===b)break}
      var md=region.map(function(e){return fixed(e)?'':blk(e)}).filter(Boolean).join('\n\n');
      var old=region.map(function(e){return e.getAttribute('data-m')||''}).filter(Boolean).join('\n\n');
      if(md===old)return null;
      var start=0;for(var i=0;i<region.length;i++)if(region[i].hasAttribute('data-l')){start=+region[i].getAttribute('data-l');break}
      var nx=b.nextElementSibling;
      return {md:md,start:start,next:nx&&nx.hasAttribute('data-l')?+nx.getAttribute('data-l'):0}}
    function patch(lines){
      var list=kids(),ok=list.filter(counts);
      if(ok.length!==lines.length)return false;
      var i=0;list.forEach(function(el){if(counts(el)){el.setAttribute('data-l',lines[i++])}else{el.removeAttribute('data-l')}});
      stamp();return true}
    window.__md={enable:enable,poll:poll,patch:patch,stamp:stamp};
    })()
    """#
}
