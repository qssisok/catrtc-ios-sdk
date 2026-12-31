'use strict';
(() => {
  const one = s => document.querySelector(s);
  const all = s => [...document.querySelectorAll(s)];
  function theme(value) {
    document.documentElement.dataset.theme=value;
    const name=value==='dark'?'切换到浅色主题':'切换到深色主题';
    one('#theme').title=name;
    one('#theme').setAttribute('aria-label',name);
  }
  const preference='catrtc-docs.theme';
  let saved;
  try {saved=localStorage.getItem(preference)} catch {}
  theme(saved || (matchMedia('(prefers-color-scheme:dark)').matches ? 'dark':'light'));
  one('#theme').onclick=()=>{
    const value=document.documentElement.dataset.theme==='dark'?'light':'dark';
    theme(value);
    try {localStorage.setItem(preference,value)} catch {}
  };
  const menu=one('#menu'), side=one('#side');
  function reveal(visible) {
    menu.setAttribute('aria-expanded',String(visible));
    one('#shade').hidden=!visible;
    side.classList.toggle('open',visible);
    if(visible) side.querySelector('[aria-current]').focus();
  }
  menu.onclick=()=>reveal(!side.classList.contains('open'));
  one('#shade').onclick=()=>reveal(false);
  matchMedia('(max-width:790px)').addEventListener('change',()=>reveal(false));
  const active=side.querySelector('[aria-current]');
  if (active.offsetTop>side.clientHeight-60) side.scrollTop=active.offsetTop-side.clientHeight/2;
  for(const link of all('.local a'))link.onclick=()=>{link.parentNode.open=false};
  // The original Pages homepage used #s00 … #s20. Other pages have their own section IDs.
  const chapters = [
    '#clients', 'prepare.html', 'ios.html#install', 'ios.html#auth', 'ios.html#session',
    'android.html', 'windows.html', 'ios.html#events', 'quality.html', 'releases.html',
    'ios.html#music', 'start.html', 'token.html', 'samples.html', 'api.html', 'usage.html',
    'webhook.html', 'errors.html', 'account.html', 'billing.html', '#deployment'
  ];
  function showSection() {
    if (one('#clients') && /^#s(?:[01]\d|20)$/.test(location.hash)) {
      location.replace(chapters[Number(location.hash.slice(2))]);
      return;
    }
    const target=document.getElementById(location.hash.slice(1));
    const fold=target?.closest('details');
    if(!fold)return;
    fold.open=true;
    target.scrollIntoView({block:'start'});
  }
  addEventListener('hashchange',showSection);
  showSection();
  for(const btn of all('.download')) {
    btn.hidden=false;
    btn.onclick=()=>{
      const code=btn.closest('.snippet').querySelector('code').textContent;
      const link=document.createElement('a');
      link.href=URL.createObjectURL(new Blob([code],{type:'text/plain;charset=utf-8'}));
      link.download=btn.dataset.file;
      link.click();
      setTimeout(()=>URL.revokeObjectURL(link.href),30000);
    };
  }
  for(const btn of all('.copy')) btn.onclick=async()=>{
    const code=btn.closest('.snippet').querySelector('code');
    const label=btn.querySelector('span');
    const original=btn.dataset.original || (btn.dataset.original=label.textContent);
    try {
      await navigator.clipboard.writeText(code.textContent);
      label.textContent='已复制';
    } catch {
      const preview=code.closest('details');
      if(preview)preview.open=true;
      const selection=window.getSelection();
      selection.selectAllChildren(code);
      try {label.textContent=document.execCommand('copy')?'已复制':'已选中，请手动复制'}
      catch {label.textContent='已选中，请手动复制'}
    }
    clearTimeout(btn.timer);
    btn.timer=setTimeout(()=>label.textContent=original,2200);
  };

  const outline=all('.outline a');
  const targets=outline.map(a=>document.getElementById(a.hash.slice(1)));
  function indicator(){
    let idx=0;
    targets.forEach((target,i)=>{if(target.getBoundingClientRect().top<115)idx=i});
    if(innerHeight+scrollY>=document.documentElement.scrollHeight-3)idx=targets.length-1;
    outline.forEach((a,i)=>a.classList.toggle('now',idx===i));
  }
  addEventListener('scroll',indicator,{passive:true});
  indicator();

  // All matching and highlighting stays local. Never interpret the query as markup.
  const dialog=one('#finder'), query=one('#query'), results=one('#results');
  const entries=window.docsIndex.map(([url,title,body])=>({url,title,body,lower:(title+' '+body).toLowerCase()}));
  let cursor=0;
  function highlight(node,text,term){
    const pos=term?text.toLowerCase().indexOf(term):-1;
    if(pos<0){node.textContent=text;return}
    const mark=document.createElement('mark');
    mark.textContent=text.slice(pos,pos+term.length);
    node.append(text.slice(0,pos),mark,text.slice(pos+term.length));
  }
  function draw(){
    cursor=0;
    const q=query.value.trim().toLowerCase(), terms=q.split(/\s+/);
    const matches=q?entries.filter(item=>terms.every(t=>item.lower.includes(t)))
      .sort((a,b)=>rank(b)-rank(a)).slice(0,24):entries.filter(item=>
        ['ios.html','android.html','windows.html','token.html','samples.html','quality.html'].includes(item.url));
    function rank(item){
      const title=item.title.toLowerCase();
      return (title===q?10:0)+(title.startsWith(q)?4:0)+(title.includes(q)?2:0)+(item.url.includes('#')?0:1);
    }
    results.replaceChildren();
    if(!matches.length){
      const p=document.createElement('p');
      p.textContent='没有匹配的内容，试试“进房”“AppID”或“无声”。';
      results.append(p);
    }
    for(const {title,body,url} of matches){
      const link=document.createElement('a');
      link.href=url;
      link.onclick=()=>{
        dialog.close();
        if(link.href===location.href)showSection();
      };
      highlight(link,title,terms[0]);
      if(body){
        const offset=body.toLowerCase().indexOf(terms[0]);
        const preview=document.createElement('span');
        highlight(preview,(offset>18?'…':'')+body.slice(Math.max(0,offset-18),Math.max(112,offset+90)),terms[0]);
        link.append(preview);
      }
      if(!results.childElementCount)link.classList.add('chosen');
      results.append(link);
    }
    results.scrollTop=0;
  }
  one('#open kbd').textContent=/Mac|iPhone|iPad/.test(navigator.platform)?'⌘ K':'Ctrl K';
  function openSearch(){
    reveal(false);
    query.value='';
    draw();
    dialog.showModal();
    query.focus();
  }
  one('#open').onclick=openSearch;
  one('#close').onclick=()=>dialog.close();
  dialog.onclick=e=>{if(e.target===dialog)dialog.close()};
  query.oninput=draw;
  document.addEventListener('keydown',e=>{
    if(e.isComposing)return;
    if(!dialog.open&&((e.key.toLowerCase()==='k'&&(e.ctrlKey||e.metaKey))||e.key==='/')){
      e.preventDefault();
      openSearch();
    }else if(e.key==='Escape'&&side.classList.contains('open')){
      reveal(false);
      menu.focus();
    }else if(dialog.open&&document.activeElement===query){
      const links=all('#results a');
      if(!links.length)return;
      if(['ArrowDown','ArrowUp'].includes(e.key)){
        e.preventDefault();
        links[cursor].classList.remove('chosen');
        cursor=(cursor+(e.key==='ArrowDown'?1:-1)+links.length)%links.length;
        links[cursor].classList.add('chosen');
        links[cursor].scrollIntoView({block:'nearest'});
      }else if(e.key==='Enter'){
        e.preventDefault();
        links[cursor].click();
      }
    }
  });
})();
