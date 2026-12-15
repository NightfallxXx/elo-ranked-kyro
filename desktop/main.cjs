const {app,BrowserWindow,shell,session}=require('electron');
const RPC=require('discord-rpc');
const SITE='https://elo-ranked-kyro.vercel.app';
let win,rpc,timer,started=Date.now();
const clientId=process.env.KYRO_DISCORD_CLIENT_ID||require('./package.json').discordClientId;
function allowed(url){try{return new URL(url).origin===SITE}catch{return false}}
function presence(){if(!clientId||!/^\d{17,22}$/.test(clientId))return;rpc=new RPC.Client({transport:'ipc'});rpc.on('ready',()=>{rpc.setActivity({details:'Joue à KYRO RANKED',state:'En ligne',startTimestamp:started,instance:false,buttons:[{label:'Jouer à KYRO',url:SITE}]}).catch(()=>{})});rpc.login({clientId}).catch(()=>{rpc.destroy().catch(()=>{});rpc=null;timer=setTimeout(presence,30000)})}
function open(){win=new BrowserWindow({width:1280,height:800,minWidth:800,minHeight:500,autoHideMenuBar:true,backgroundColor:'#09111e',webPreferences:{nodeIntegration:false,contextIsolation:true,sandbox:true}});win.webContents.setWindowOpenHandler(({url})=>{if(/^https:\/\//.test(url))shell.openExternal(url);return {action:'deny'}});win.webContents.on('will-navigate',(e,url)=>{if(!allowed(url)){e.preventDefault();if(/^https:\/\//.test(url))shell.openExternal(url)}});win.webContents.on('before-input-event',(e,input)=>{if(input.type==='keyDown'&&input.key==='F11'){win.setFullScreen(!win.isFullScreen());e.preventDefault()}});win.loadURL(SITE).catch(()=>{});}
app.whenReady().then(()=>{session.defaultSession.setPermissionRequestHandler((wc,p,cb)=>cb(false));open();presence()});app.on('window-all-closed',()=>app.quit());app.on('before-quit',()=>{clearTimeout(timer);if(rpc)rpc.destroy().catch(()=>{})});
