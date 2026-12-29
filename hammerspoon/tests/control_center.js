// 由离线 WKWebView 执行。用真实控件发送消息，手动送回模拟的 Lua 响应。
(() => {
  const check=(ok,message)=>{if(!ok) throw Error(message)};
  const tab=page=>document.querySelector('[data-page="'+page+'"]');
  const layout=page=>{
    check(tab(page).getAttribute("aria-current")==="page",page+" 导航状态错误");
    check(document.documentElement.scrollWidth<=window.innerWidth,page+" 页面横向溢出");
  };
  const open=page=>{tab(page).click();layout(page)};
  const arrow=(page,key,mods={})=>tab(page).dispatchEvent(
    new KeyboardEvent("keydown",{key,cancelable:true,...mods}));
  const samples={close:3,cmdClick:0,switch:2,d:1,z:0};
  const app={
    name:"测试 <b>应用</b>",bundle:"test.reader",excluded:{},
    dock:{hoverDelay:0,hideDelay:0,autoReopen:true,custom:false,fixed:false},
    manual:{menu:true,night:false},samples:{mouse:samples,trackpad:samples},
    paste:{allowed:["test.notes"],enabled:true,fixed:false,restricted:false}
  };
  renderSettings({...app,page:"app"});
  check(document.querySelector("h1").textContent===app.name,"名称按文本显示");
  const [hover,hide]=document.querySelectorAll("input");
  hover.value="0.35";hover.dispatchEvent(new Event("change"));
  hide.focus();hide.value="0.27";
  renderSettings({...app, dock:{...app.dock,hoverDelay:0.35,custom:true}});
  check(hide===document.activeElement&&hide.value==="0.27","延迟响应不能中断下一项编辑");
  const toggle=document.querySelector('[role="switch"]');
  toggle.click(); renderSettings({...app,excluded:{gestures:true}});
  check(toggle.getAttribute("aria-checked")==="true","应用开关按保存结果显示");

  layout("app");
  check(arrow("app","ArrowLeft",{ctrlKey:true}),"不应拦截系统桌面快捷键");
  check(!arrow("app","ArrowRight")&&document.activeElement===tab("paste"),"方向键切换分区");
  layout("paste");
  const switches=()=>document.querySelectorAll("#settings button");
  check(switches()[2].disabled,"未限制自动粘贴时禁止移除名单项");
  switches()[0].click();
  renderSettings({...app,paste:{...app.paste,restricted:true}});
  check(!switches()[2].disabled,"启用限制后可移除名单项");
  switches()[0].click();
  check($("confirm").open,"取消限制需要确认");
  $("cancel").click();

  open("gestures");
  switches()[1].click();
  check(switches()[3].disabled,"没有样本的手势不可清除");
  switches()[2].click();$("cancel").click();
  switches()[2].click();$("accept").click();
  open("display");
  check(switches()[1].getAttribute("aria-checked")==="true","菜单栏手动状态错误");
  switches()[0].click();

  open("performance");
  const metric={kind:"window",name:"same",running:0,count:1,lastMs:30,maxMs:30,totalMs:30,slow:1,failures:0};
  const task={...metric,kind:"task",running:1,count:0,totalMs:0,maxMs:0,slow:0};
  const snapshot={enabled:true,version:2,threshold:30,rows:[task,metric]};
  renderMetrics(snapshot);
  layout("performance");
  const rows=$("rows").rows, first=rows[0], second=rows[1];
  check(rows.length===2&&second.cells[3].textContent==="—","保留同名跨分类项，运行中不显示非法平均值");
  const observer=new MutationObserver(()=>{});
  observer.observe($("rows"),{subtree:true,attributes:true,childList:true,characterData:true});
  renderMetrics(snapshot);
  check(!observer.takeRecords().length,"相同数据不应更新表格节点或属性");
  renderMetrics({...snapshot,version:3,rows:[metric,{...task,running:0,count:1,totalMs:40,maxMs:40}]});
  check(rows[0]===second&&rows[1]===first,"排序变化后应复用指标行");
  check(rows[0].cells[3].textContent==="40.00"&&rows[0].cells[0].lastChild.hidden,"指标更新不完整");
  $("filter").value="issues";$("filter").dispatchEvent(new Event("change"));
  check(rows.length===1&&rows[0]===first,"慢查询筛选失效");
  $("pause").click();
  $("reset").click();$("accept").click();
  renderMetrics({...snapshot,enabled:false,version:4,rows:{}});
  check($("reset").disabled&&rows.length===1&&rows[0].cells.length===1,"空表处理失败");
  observer.takeRecords();
  renderMetrics({...snapshot,enabled:false,version:4,rows:[]});
  check(!observer.takeRecords().length,"筛选结果为空时也应复用提示行");
  observer.disconnect();
  check(!arrow("performance","ArrowRight")&&document.activeElement===tab("app"),"末尾回到第一个分区");
  layout("app");
  return window.innerWidth;
})()
