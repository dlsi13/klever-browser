"use strict";
// Vertical tabs. The existing tab list, the "+" button and the window keys are moved,
// not copied, so every handler in ui.js keeps working in both layouts.
Object.assign(paths,{
 vtabs:"M5 3.5H19Q21 3.5 21 5.5V18.5Q21 20.5 19 20.5H5Q3 20.5 3 18.5V5.5Q3 3.5 5 3.5ZM9.5 4V20M5.5 8H7M5.5 11.5H7M5.5 15H7",
 htabs:"M5 3.5H19Q21 3.5 21 5.5V18.5Q21 20.5 19 20.5H5Q3 20.5 3 18.5V5.5Q3 3.5 5 3.5ZM3.5 9H20.5M6.5 6.3H8.5M11 6.3H13",
 fold:"M11 6 5 12 11 18M19 6 13 12 19 18",
 unfold:"M13 6 19 12 13 18M5 6 11 12 5 18"
});
for(const el of $$("#vcol [data-icon],#strip [data-icon=vtabs]"))el.innerHTML=icon(el.dataset.icon);
$("#addTab").insertAdjacentHTML("beforeend",'<span class="vlabel">Новая вкладка</span>');
let vertical=false;
function placeTabs(){
 const want=!!p.vtabs,list=$("#tabs"),add=$("#addTab"),keys=$("#windowKeys");
 if(want!==vertical){
  vertical=want;
  if(want){
   $("#vcol").append(list,add);
   $("#tools").append(keys);
   document.body.classList.remove("iconTabs");
  }else{
   $("#strip [data-go=vtabs]").after(list,add);
   $("#strip").append(keys);
  }
  fitKey="";
  // The close button exists only in the column: drop cached markup so redraw rebuilds every tab.
  for(const b of list.children)b.snapshot=b.markup=null;
  if(state.tabs)redraw();
  requestAnimationFrame(()=>{fitTabs();refreshEdges(true);$(".tab.selected")?.scrollIntoView({block:"nearest",inline:"nearest"})});
 }
 const fold=$("#vcol [data-go=vfold]"),wide=p.vtabsWide!==false,glyph=wide?"fold":"unfold";
 if(fold.dataset.icon!==glyph){fold.dataset.icon=glyph;fold.innerHTML=icon(glyph)}
 fold.title=wide?"Свернуть панель вкладок":"Развернуть панель вкладок";
}
