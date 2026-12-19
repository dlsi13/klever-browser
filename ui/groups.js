"use strict";
// Tab context menu and tab groups. Membership lives on the tab (C#), names and colours in the options.
Object.assign(paths,{
 copy:"M9 8H19Q20 8 20 9V20Q20 21 19 21H9Q8 21 8 20V9Q8 8 9 8ZM5 16H4.5Q4 16 4 15.5V4.5Q4 4 4.5 4H15.5Q16 4 16 4.5V5",
 group:"M3 7.5Q3 5.5 5 5.5H9.5L11.5 7.5H19Q21 7.5 21 9.5V17Q21 19 19 19H5Q3 19 3 17ZM12 10.5V16M9.25 13.25H14.75",
 ungroup:"M3 7.5Q3 5.5 5 5.5H9.5L11.5 7.5H19Q21 7.5 21 9.5V17Q21 19 19 19H5Q3 19 3 17ZM9.25 13.25H14.75",
 others:"M4 6H20M4 12H14M4 18H14M17 15L21 19M21 15L17 19",
 right:"M4 6H12M4 12H12M4 18H12M15 9 18 12 15 15M18 12H21",
 restore:"M4 9H15A5 5 0 0 1 15 19H9M8 5 4 9 8 13"
});
const groupColors=[["accent","Тема"],["#ff8f7a","Коралл"],["#ffc46b","Янтарь"],["#9be77a","Лайм"],["#5fd4c4","Лагуна"],["#6fb2ff","Небо"],["#a58bff","Сирень"],["#ff8fc8","Сакура"],["#a6b0bd","Графит"]];
const groupOf=id=>(p.tabGroups||={})[id]||(p.tabGroups[id]={name:"",color:"accent",fold:false});
const tint=g=>g.color==="accent"?"var(--accent)":g.color;
// A new group has no tabs until C# answers; keep its name and colour meanwhile.
const pendingGroups=new Set();
const tabWord=n=>n%10===1&&n%100!==11?"вкладка":n%10>=2&&n%10<=4&&(n%100<10||n%100>=20)?"вкладки":"вкладок";

// Group labels are placed in front of the first tab of each group after every redraw.
function decorateGroups(){
 const list=$("#tabs");
 for(const chip of list.querySelectorAll(".gchip"))chip.remove();
 const used=new Set();
 let previous="";
 for(const t of state.tabs){
  const b=$("#tab"+t.id),id=t.group||"";
  if(!b)continue;
  b.classList.toggle("grouped",!!id);
  if(!id){b.classList.remove("gfold");b.style.removeProperty("--g");previous="";continue}
  used.add(id);
  const g=groupOf(id);
  b.style.setProperty("--g",tint(g));
  b.classList.toggle("gfold",!!g.fold&&t.id!==state.id);
  if(id!==previous){
   const count=state.tabs.filter(x=>x.group===id).length;
   const chip=document.createElement("button");
   chip.className="gchip";chip.dataset.gid=id;chip.style.setProperty("--g",tint(g));
   chip.setAttribute("aria-expanded",!g.fold);
   chip.title=(g.name||"Группа")+" · "+count+" "+tabWord(count)+"\nЩелчок — свернуть или развернуть · Правая кнопка — настроить";
   chip.innerHTML='<i></i><span>'+esc(g.name)+'</span>'+(g.fold?'<b>'+count+'</b>':"")+icon("down");
   list.insertBefore(chip,b);
  }
  previous=id;
 }
 let stale=false;
 paintPicks();
 for(const id of used)pendingGroups.delete(id);
 for(const id of Object.keys(p.tabGroups||{}))if(!used.has(id)&&!pendingGroups.has(id)){delete p.tabGroups[id];stale=true}
 if(stale)save();
}
$("#tabs").addEventListener("click",e=>{
 const chip=e.target.closest(".gchip");
 if(!chip)return;
 e.stopPropagation();
 const g=groupOf(chip.dataset.gid);g.fold=!g.fold;save();decorateGroups();
});
$("#tabs").addEventListener("contextmenu",e=>{
 const chip=e.target.closest(".gchip");
 if(chip){e.preventDefault();groupMenu(chip.dataset.gid,e.clientX,e.clientY)}
});

// Several tabs: Ctrl+click adds or removes one, Shift+click takes the range from the active tab.
// Dragging a picked tab moves all picked tabs; the menu then acts on all of them.
const picked=new Set();
function paintPicks(){
 for(const id of [...picked])if(!state.tabs.some(t=>t.id===id))picked.delete(id);
 for(const b of $$("#tabs .tab"))b.classList.toggle("picked",picked.has(+b.dataset.id));
}
function pickTab(id,range){
 if(range){
  const order=state.tabs.map(t=>t.id),a=order.indexOf(state.id),b=order.indexOf(id);
  picked.clear();
  for(let i=Math.min(a,b);i<=Math.max(a,b);i++)picked.add(order[i]);
 }else{
  if(!picked.size)picked.add(state.id);
  if(picked.has(id))picked.delete(id);else picked.add(id);
 }
 paintPicks();
}
function clearPicks(){if(picked.size){picked.clear();paintPicks()}}
const pickedInOrder=()=>state.tabs.map(t=>t.id).filter(id=>picked.has(id));
function dropTabs(dragged,target){
 if(picked.has(dragged)&&picked.size>1){send("moveMany",[pickedInOrder(),target]);clearPicks()}
 else send("move",[dragged,target]);
}
// The menu. A site is a separate window above the shell, so while the menu is open
// the shell shows a still picture of the page and Klever hides the real one.
const ctx=document.createElement("div");ctx.id="ctx";ctx.hidden=true;ctx.setAttribute("role","menu");
const still=document.createElement("img");still.id="still";still.alt="";still.hidden=true;
document.body.append(still,ctx);
let frozen=false,menuAt=[0,0];
const item=(kind,value,glyph,label,hint="",off=false)=>
 '<button class="row menuitem" role="menuitem" data-'+kind+'="'+value+'"'+(off?" disabled":"")+'>'+icon(glyph)+'<span class="trim">'+label+'</span><small>'+hint+'</small></button>';
function openMenu(html,x,y){
 menuAt=[x,y];
 ctx.innerHTML=html;ctx.hidden=false;
 const r=ctx.getBoundingClientRect();
 ctx.style.left=Math.max(6,Math.min(x,innerWidth-r.width-6))+"px";
 ctx.style.top=Math.max(6,Math.min(y,innerHeight-r.height-6))+"px";
 if(animateUI())ctx.animate([{opacity:0,transform:"translateY(-4px) scale(.97)"},{opacity:1,transform:"none"}],{duration:140,easing:"cubic-bezier(.2,.8,.3,1)"});
 if(tab.url&&!frozen){frozen=true;send("freeze")}
}
function closeMenu(){
 if(ctx.hidden)return;
 ctx.hidden=true;ctx.replaceChildren();
 if(frozen){frozen=false;still.hidden=true;still.removeAttribute("src");send("thaw")}
}
function tabMenu(id,x,y){
 const t=state.tabs.find(x=>x.id===id);
 if(!t)return;
 if(picked.has(id)&&picked.size>1){manyMenu(x,y);return}
 clearPicks();
 const last=state.tabs.at(-1).id===id,others=state.tabs.length>1;
 const groups=[...new Set(state.tabs.map(x=>x.group).filter(g=>g&&g!==t.group))];
 let html=item("tab","reloadTab","refresh","Обновить","",!t.url)+
  item("tab","duplicate","copy","Дублировать")+
  (t.url?item("tab","mute",t.muted?"audio":"mute",t.muted?"Включить звук":"Выключить звук"):"")+
  (t.url?item("tab","keepTab","sleep",t.keep?"Разрешить сон":"Не усыплять"):"")+
  "<hr>"+item("tab","groupNew","group","Добавить в новую группу")+
  groups.map(g=>'<button class="row menuitem" role="menuitem" data-join="'+esc(g)+'"><i class="dot" style="--g:'+tint(groupOf(g))+'"></i><span class="trim">В группу «'+esc(groupOf(g).name||"Без названия")+'»</span></button>').join("")+
  (t.group?item("tab","ungroup","ungroup","Убрать из группы"):"")+
  "<hr>"+item("tab","close","x","Закрыть","Ctrl+W")+
  item("tab","closeOthers","others","Закрыть другие","",!others)+
  item("tab","closeRight",p.vtabs?"down":"right",p.vtabs?"Закрыть вкладки ниже":"Закрыть вкладки справа","",last)+
  item("tab","restore","restore","Вернуть закрытую","Ctrl+Shift+T",!state.reopen);
 ctx.dataset.id=id;
 openMenu(html,x,y);
}
function manyMenu(x,y){
 const ids=pickedInOrder(),n=ids.length;
 const groups=[...new Set(state.tabs.map(t=>t.group).filter(Boolean))];
 const html='<div class="ctxhead">Выбрано: '+n+" "+tabWord(n)+'</div>'+
  item("many","groupNew","group","Добавить в новую группу")+
  groups.map(g=>'<button class="row menuitem" role="menuitem" data-joinmany="'+esc(g)+'"><i class="dot" style="--g:'+tint(groupOf(g))+'"></i><span class="trim">В группу «'+esc(groupOf(g).name||"Без названия")+'»</span></button>').join("")+
  item("many","ungroup","ungroup","Убрать из групп")+"<hr>"+
  item("many","close","x","Закрыть выбранные");
 openMenu(html,x,y);
}function groupMenu(gid,x,y){
 const g=groupOf(gid);
 const html='<input class="field gname" maxlength="40" placeholder="Название группы" value="'+esc(g.name)+'" aria-label="Название группы">'+
  '<div class="gcolors">'+groupColors.map(([c,n])=>'<button data-color="'+c+'" title="'+n+'" aria-pressed="'+(g.color===c)+'" style="--g:'+(c==="accent"?"var(--accent)":c)+'"></button>').join("")+'</div><hr>'+
  item("group","groupNewTab","plus","Новая вкладка в группе")+
  item("group","fold",g.fold?"down":"back",g.fold?"Развернуть":"Свернуть")+
  item("group","groupUngroup","ungroup","Разгруппировать")+
  item("group","groupClose","x","Закрыть группу");
 ctx.dataset.gid=gid;
 openMenu(html,x,y);
 const name=ctx.querySelector(".gname");name.focus();name.select();
}
ctx.addEventListener("click",e=>{
 const b=e.target.closest("button");
 if(!b||b.disabled)return;
 e.stopPropagation();
 const d=b.dataset,id=+ctx.dataset.id,gid=ctx.dataset.gid;
 if(d.color){groupOf(gid).color=d.color;save();decorateGroups();groupMenu(gid,...menuAt);return}
 if(d.join){closeMenu();send("group",[id,d.join]);return}
 if(d.joinmany){closeMenu();send("groupMany",[pickedInOrder(),d.joinmany]);clearPicks();return}
 if(d.many){
  const ids=pickedInOrder();closeMenu();clearPicks();
  if(d.many==="close")send("closeMany",ids);
  else if(d.many==="ungroup")send("groupMany",[ids,""]);
  else{const fresh="g"+Date.now().toString(36);groupOf(fresh).color=groupColors[1+Object.keys(p.tabGroups).length%(groupColors.length-1)][0];pendingGroups.add(fresh);save();send("groupMany",[ids,fresh])}
  return;
 }
 if(d.group==="fold"){const g=groupOf(gid);g.fold=!g.fold;save();decorateGroups();closeMenu();return}
 if(d.group){closeMenu();send(d.group,gid);return}
 switch(d.tab){
 case "groupNew":{
  const fresh="g"+Date.now().toString(36);
  const n=Object.keys(p.tabGroups||{}).length;
  groupOf(fresh).color=groupColors[1+n%(groupColors.length-1)][0];pendingGroups.add(fresh);save();
  send("group",[id,fresh]);
  // Name the new group right away, as browsers do.
  setTimeout(()=>{if(!ctx.hidden)groupMenu(fresh,...menuAt)},60);
  delete ctx.dataset.id;return;
 }
 case "ungroup":closeMenu();send("group",[id,""]);return;
 case "restore":closeMenu();send("restore");return;
 default:closeMenu();send(d.tab,id);
 }
});
ctx.addEventListener("input",e=>{
 if(!e.target.classList.contains("gname"))return;
 groupOf(ctx.dataset.gid).name=e.target.value.trim();decorateGroups();
});
ctx.addEventListener("change",e=>{if(e.target.classList.contains("gname"))save()});
ctx.addEventListener("keydown",e=>{
 if(e.key==="Enter"&&e.target.classList.contains("gname")){save();closeMenu();return}
 if(e.key!=="ArrowDown"&&e.key!=="ArrowUp")return;
 e.preventDefault();
 const items=[...ctx.querySelectorAll("button:not(:disabled),input")],i=items.indexOf(document.activeElement);
 items[(i+(e.key==="ArrowDown"?1:-1)+items.length)%items.length]?.focus();
});
document.addEventListener("pointerdown",e=>{if(!ctx.hidden&&!ctx.contains(e.target))closeMenu()},true);
document.addEventListener("keydown",e=>{if(e.key==="Escape"){if(ctx.hidden)clearPicks();closeMenu()}},true);
for(const type of ["blur","resize"])window.addEventListener(type,()=>{if(!ctx.hidden&&!ctx.contains(document.activeElement))closeMenu()});
chrome.webview.addEventListener("message",({data:m})=>{
 if(!("frozen" in m))return;
 if(!frozen||!m.frozen)return;
 const [left,top,right]=lastLayout.split(",").map(Number);
 Object.assign(still.style,{left:left+"px",top:top+"px",width:(innerWidth-left-right)+"px",height:(innerHeight-top)+"px"});
 still.onload=()=>{if(frozen){still.hidden=false;send("frozenShown")}};
 still.src="data:image/jpeg;base64,"+m.frozen;
});
