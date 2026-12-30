import Foundation
import CryptoKit

public struct Hh3dRemotePlayerPolicy: Codable, Sendable {
    public var embedMode: String
    public var referrerPolicy: String
    public var embedHostPatterns: [String]
    public var autoFallbackHls: Bool
    public var fallbackTimeoutSec: Int
    public var agentPatchVersion: String
    public var agentPatchSha256: String
    public var agentPatchJs: String

    public static let defaultHh3d = Hh3dRemotePlayerPolicy(
        embedMode: "iframe_html",
        referrerPolicy: "unsafe-url",
        embedHostPatterns: ["streamfree.vip"],
        autoFallbackHls: true,
        fallbackTimeoutSec: 14,
        agentPatchVersion: "",
        agentPatchSha256: "",
        agentPatchJs: ""
    )

    public static let defaultNguonc = Hh3dRemotePlayerPolicy(
        embedMode: "iframe_script",
        referrerPolicy: "origin",
        embedHostPatterns: ["streamc.xyz"],
        autoFallbackHls: true,
        fallbackTimeoutSec: 14,
        agentPatchVersion: "",
        agentPatchSha256: "",
        agentPatchJs: ""
    )
}

public struct Hh3dServerOption: Identifiable, Hashable, Sendable {
    public let id: String
    public let type: String
    public let label: String
    public let directHlsUrl: String

    public init(type: String, label: String, directHlsUrl: String = "") {
        self.id = type
        self.type = type
        self.label = label
        self.directHlsUrl = directHlsUrl
    }
}

public struct Hh3dEmbedResolution: Sendable {
    public let epUrl: String
    public let embedUrl: String
    public let directHlsUrl: String
    public let pageMode: Bool
    public let selectedType: String
    public let servers: [Hh3dServerOption]
    public let viaFallback: Bool

    public init(
        epUrl: String,
        embedUrl: String,
        directHlsUrl: String = "",
        pageMode: Bool,
        selectedType: String,
        servers: [Hh3dServerOption],
        viaFallback: Bool
    ) {
        self.epUrl = epUrl
        self.embedUrl = embedUrl
        self.directHlsUrl = directHlsUrl
        self.pageMode = pageMode
        self.selectedType = selectedType
        self.servers = servers
        self.viaFallback = viaFallback
    }
}

public struct NguoncSearchHit: Sendable {
    public let slug: String
    public let title: String
    public let poster: String
    public let badge: String
}

public struct Hh3dSearchHit: Identifiable, Hashable, Sendable {
    public let id: String
    public let siteId: String
    public let siteName: String
    public let title: String
    public let movieUrl: String
    public let watchUrl: String
    public let poster: String
    public let badge: String

    public func toChannelItem() -> ChannelItem {
        let meta = badge.isEmpty ? siteName : "\(siteName) · \(badge)"
        return ChannelItem(
            id: "hh3d-s-\(siteId)-\(movieUrl.hashValue)",
            name: title,
            url: watchUrl,
            logo: poster,
            group: siteName,
            episodesUrl: watchUrl,
            isInfoCard: false,
            searchProvider: "hh3d",
            searchSlug: movieUrl,
            searchBadge: meta
        )
    }
}

/// Direct on-device resolver for Hoat Hinh 3D & Rap Phim 8 (NguonC) - Android APK v1.0.15 parity.
/// Resolves episode lists, Halim multi-tab Thuyết minh / Vietsub servers, direct HLS m3u8 (for tvOS),
/// and iframe[src] / embed URLs directly on-device with automatic Worker gateway fallback.
public final class Hh3dResolver: @unchecked Sendable {
    public static let shared = Hh3dResolver()

    public static let userAgent =
        "Mozilla/5.0 (iPhone; CPU iPhone OS 17_6 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.6 Mobile/15E148 Safari/604.1"

    /// Injected via WKUserScript(forMainFrameOnly: false) atDocumentStart into 3D/NguonC embed frames.
    /// Full Android v1.0.15 parity: `__lxb_hide_ui_style` last-child enforcer, `BLK_POSTER`,
    /// `HTMLMediaElement.prototype.controls` & `setAttribute` lock, `__lxbEnforceUi` + anti-recursion
    /// `MutationObserver`, complete JW/VJS/Plyr/Art/DPlayer/XGPlayer hide CSS, `hasFrame`, and `hlsInst.levels`.
    public static let playerAgentJs: String = """
    (function(){
      var h=(location.hostname||'').toLowerCase();
      if(h.indexOf('youtube')>=0||h.indexOf('youtu.be')>=0)return;
      if((location.pathname||'').indexOf('__luxubu_3d_host__')>=0)return;
      if(window.__luxubu3dAgent){try{if(window.__lxbEnforceUi)window.__lxbEnforceUi();}catch(e){}return;}
      window.__luxubu3dAgent=1;
      try{window.open=function(){return null;};}catch(e){}
      var BLK_POSTER='data:image/gif;base64,R0lGODlhAQABAIAAAAUEBAAAACwAAAAAAQABAAACAkQBADs=';
      var HIDE_STYLE_ID='__lxb_hide_ui_style';
      var HIDE_SEL='.jw-controls,.jw-controls-backdrop,.jw-controlbar,.jw-top,.jw-title,.jw-display,.jw-display-controls,.jw-display-container,.jw-display-icon-container,.jw-display-icon-display,.jw-display-icon-rewind,.jw-display-icon-next,.jw-icon-display,.jw-buffer,.jw-svg-icon-buffer,.jw-overlays,.jw-overlay,.jw-logo,.jw-preview,.jw-nextup-container,.jw-nextup,.jw-rightclick,.jw-settings-menu,.jw-settings-submenu,.jw-shortcuts-tooltip,.jw-tooltip,.jw-time-tip,.jw-volume-tip,.jw-slider-time,.jw-slider-container,.jw-slider-volume,.jw-float-bar,.jw-modal,.jw-plugin,.jw-ad-message,.jw-skip,.jw-captions-window-inactive,.jw-time-update,.jw-volume-update,.stream-load-progress,.stream-load-progress-value,.stream-load-progress-caption,.stream-player-ticker,.stream-settings-panel,.stream-mobile-lock-button,.stream-mobile-lock-shield,.stream-double-tap-feedback,.stream-resume,.stream-playback-recovery,.stream-player-error,.stream-seek-backward,.stream-seek-forward,.stream-seek-icon,.forward-display-button,.forward-control-bar-button,.vjs-control-bar,.vjs-big-play-button,.vjs-loading-spinner,.vjs-poster,.vjs-modal-dialog,.plyr__controls,.plyr__poster,.plyr__control--overlaid,.art-bottom,.art-controls,.art-loading,.art-state,.art-notice,.art-info,.dplayer-controller,.dplayer-controller-mask,.dplayer-bezel,.dplayer-notice,.xgplayer-controls,.xgplayer-start,.xgplayer-loading,.mejs__controls,.mejs__overlay';
      var HIDE_CSS='html,body,iframe{margin:0!important;padding:0!important;background:#000!important;overflow:hidden!important;width:100%!important;height:100%!important}'+
        'html body video,html body #player .jw-media video.jw-video,html body .jwplayer.jw-skin-streamlite .jw-media video.jw-video,html body .jwplayer.jw-skin-streamlite.stream-fixed-aspect:not(.jw-flag-ads) .jw-media video.jw-video{position:fixed!important;top:0!important;right:0!important;bottom:0!important;left:0!important;inset:0!important;width:100vw!important;height:100vh!important;max-width:100vw!important;max-height:100vh!important;transform:none!important;object-fit:var(--lxb-fit,contain)!important;background:#000!important;z-index:2147483640!important}'+
        'html body .jwplayer .jw-captions,html body #player .jw-captions{z-index:2147483645!important;pointer-events:none!important}'+
        'video::-webkit-media-controls,video::-webkit-media-controls-enclosure,video::-webkit-media-controls-panel,video::-webkit-media-controls-play-button,video::-webkit-media-controls-timeline,video::-webkit-media-controls-current-time-display,video::-webkit-media-controls-time-remaining-display,video::-webkit-media-controls-mute-button,video::-webkit-media-controls-volume-slider,video::-webkit-media-controls-fullscreen-button,video::-webkit-media-controls-overlay-play-button,video::-webkit-media-controls-start-playback-button{display:none!important;opacity:0!important;visibility:hidden!important;-webkit-appearance:none!important;pointer-events:none!important}'+
        'html body #player .jw-controls,html body #player .jw-controls *,html body .jwplayer.jw-skin-streamlite .jw-controls,html body .jwplayer.jw-skin-streamlite.stream-settings-open .jw-controls,html body .jwplayer.jw-skin-streamlite.jw-state-paused .jw-controls,html body .jwplayer.jw-skin-streamlite.jw-state-buffering .jw-controls,html body .jwplayer.jw-skin-streamlite.jw-state-buffering.stream-load-progress-active .stream-load-progress,html body .jwplayer .jw-controls-backdrop,html body .jwplayer .jw-controlbar,html body .jwplayer .jw-display,html body .jwplayer .jw-top,'+HIDE_SEL+'{display:none!important;opacity:0!important;visibility:hidden!important;pointer-events:none!important;width:0!important;height:0!important;max-width:0!important;max-height:0!important;overflow:hidden!important}';
      try{
        if(window.HTMLMediaElement&&HTMLMediaElement.prototype&&!HTMLMediaElement.prototype.__lxbNoCtrl){
          HTMLMediaElement.prototype.__lxbNoCtrl=1;
          try{Object.defineProperty(HTMLMediaElement.prototype,'controls',{configurable:true,get:function(){return false;},set:function(){try{this.removeAttribute('controls');}catch(e){}}});}catch(e){}
          var origSetAttr=Element.prototype.setAttribute;
          if(typeof origSetAttr==='function'&&!Element.prototype.__lxbAttrHook){
            Element.prototype.__lxbAttrHook=1;
            Element.prototype.setAttribute=function(n,v){if(this.tagName==='VIDEO'&&String(n||'').toLowerCase()==='controls')return;return origSetAttr.apply(this,arguments);};
          }
        }
      }catch(e){}
      var __lxbEnforcing=false,__lxbObsTimer=0;
      function ensureStyleLast(){
        try{
          var p=document.head||document.documentElement;if(!p)return;
          var st=document.getElementById(HIDE_STYLE_ID);
          if(!st){st=document.createElement('style');st.id=HIDE_STYLE_ID;st.textContent=HIDE_CSS;p.appendChild(st);}
          else if(p.lastElementChild!==st){p.appendChild(st);}
        }catch(e){}
      }
      ensureStyleLast();
      var jwInst=null,hlsInst=null,wantPlay=true,curFit='contain',jwPlayTried=0,lastJwPlayAt=0;
      function findJw(){
        if(jwInst&&typeof jwInst.getState==='function')return jwInst;
        try{if(typeof window.jwplayer==='function'){var c=window.jwplayer();if(c&&typeof c.getState==='function'){jwInst=c;return c;}}}catch(e){}
        return null;
      }
      function enforceHiddenUi(withJw){
        if(__lxbEnforcing)return;
        __lxbEnforcing=true;
        try{
          ensureStyleLast();
          if(withJw){var jw=findJw();if(jw&&typeof jw.setControls==='function'){try{if(!jw.getControls||jw.getControls())jw.setControls(false);}catch(e){}}}
          var jp=document.querySelector('.jwplayer');
          if(jp&&jp.classList){if(jp.classList.contains('stream-settings-open'))jp.classList.remove('stream-settings-open');if(jp.classList.contains('stream-load-progress-active'))jp.classList.remove('stream-load-progress-active');}
          var vs=document.querySelectorAll('video');
          for(var i=0;i<vs.length;i++){var vv=vs[i];try{if(vv.hasAttribute('controls'))vv.removeAttribute('controls');vv.controls=false;vv.playsInline=true;vv.setAttribute('playsinline','');vv.setAttribute('webkit-playsinline','');}catch(e){}}
          var nodes=document.querySelectorAll('.jw-controls,.jw-controls-backdrop,.jw-controlbar,.jw-top,.jw-display,.jw-overlays,.jw-preview,.jw-settings-menu,.jw-shortcuts-tooltip,.stream-load-progress,.stream-settings-panel,.stream-resume,.stream-playback-recovery,.stream-double-tap-feedback,.vjs-control-bar,.vjs-big-play-button,.plyr__controls,.art-controls,.art-bottom,.dplayer-controller,.xgplayer-controls');
          for(var j=0;j<nodes.length;j++){
            var nd=nodes[j];if(!nd||!nd.style)continue;
            if(nd.style.getPropertyValue('display')!=='none')nd.style.setProperty('display','none','important');
            if(nd.style.getPropertyValue('opacity')!=='0')nd.style.setProperty('opacity','0','important');
            if(nd.style.getPropertyValue('visibility')!=='hidden')nd.style.setProperty('visibility','hidden','important');
            if(nd.style.getPropertyValue('pointer-events')!=='none')nd.style.setProperty('pointer-events','none','important');
          }
        }catch(e){}finally{
          try{if(window.__lxbUiObs)window.__lxbUiObs.takeRecords();}catch(e){}
          __lxbEnforcing=false;
        }
      }
      window.__lxbEnforceUi=function(){enforceHiddenUi(true);};
      try{
        if(typeof MutationObserver==='function'&&!window.__lxbUiObs){
          window.__lxbUiObs=new MutationObserver(function(muts){
            if(__lxbEnforcing)return;
            var need=false;
            for(var m=0;m<muts.length;m++){
              var r=muts[m];
              if(r.type==='childList'){
                if(r.target===document.head){need=true;break;}
                for(var k=0;k<r.addedNodes.length;k++){
                  var an=r.addedNodes[k];
                  if(an&&an.nodeType===1){
                    var tn=an.tagName;
                    if(tn==='STYLE'||tn==='LINK'||tn==='VIDEO'||/(?:^|\\s)(?:jw-|stream-|vjs-|plyr|art-|dplayer|xgplayer)/.test(String(an.className||''))){need=true;break;}
                  }
                }
                if(need)break;
              }else if(r.target&&r.target.nodeType===1){
                if(r.target.tagName==='VIDEO'&&r.attributeName==='controls'){need=true;break;}
                if(/(?:^|\\s)(?:jw-controls|jw-controlbar|jw-display|jw-top|jw-settings|stream-load-progress|stream-settings|stream-resume|stream-playback|vjs-control|plyr__controls|art-controls|dplayer-controller)/.test(String(r.target.className||''))){need=true;break;}
              }
            }
            if(!need)return;
            if(!__lxbObsTimer){__lxbObsTimer=setTimeout(function(){__lxbObsTimer=0;enforceHiddenUi(false);},0);}
          });
          var obsRoot=document.documentElement||document.body;
          if(obsRoot)window.__lxbUiObs.observe(obsRoot,{childList:true,subtree:true,attributes:true,attributeFilter:['style','class','controls']});
        }
      }catch(e){}
      function wrapHlsCtor(H){
        if(typeof H!=='function'||H.__lxbWrapped)return H;
        try{
          if(H.prototype&&typeof H.prototype.loadSource==='function'&&!H.prototype.__lxbLs){
            H.prototype.__lxbLs=1;var origLs=H.prototype.loadSource;
            H.prototype.loadSource=function(){hlsInst=this;return origLs.apply(this,arguments);};
          }
        }catch(e){}
        H.__lxbWrapped=1;return H;
      }
      try{
        var _Hls=window.Hls;if(typeof _Hls==='function')_Hls=wrapHlsCtor(_Hls);
        Object.defineProperty(window,'Hls',{configurable:true,get:function(){return _Hls;},set:function(v){_Hls=wrapHlsCtor(v);}});
      }catch(e){}
      function stripAdsCfg(obj){
        if(!obj||typeof obj!=='object')return;
        try{delete obj.advertising;delete obj.adschedule;delete obj.adSchedule;delete obj.adTag;delete obj.vast;}catch(e){}
        try{if(Array.isArray(obj.playlist)){for(var i=0;i<obj.playlist.length;i++){var p=obj.playlist[i];if(p&&typeof p==='object'){delete p.advertising;delete p.adschedule;delete p.adSchedule;}}}}catch(e){}
      }
      function boostHls(cfg){
        if(!cfg||typeof cfg!=='object')return;
        cfg.preload='auto';cfg.autostart=true;cfg.controls=false;cfg.displaytitle=false;cfg.displaydescription=false;cfg.image=BLK_POSTER;
        stripAdsCfg(cfg);
        var prev=cfg.onHlsInit;
        if(typeof prev==='function'||!cfg.hlsjsConfig){
          cfg.onHlsInit=function(hls){
            hlsInst=hls;
            try{if(typeof prev==='function')prev.apply(this,arguments);}catch(e){}
            try{if(hls&&hls.config){hls.config.maxBufferLength=60;hls.config.maxMaxBufferLength=120;hls.config.backBufferLength=30;hls.config.lowLatencyMode=false;}}catch(e){}
          };
        }
      }
      function patchJwInst(inst){
        if(inst&&typeof inst.setup==='function'&&!inst.__lxbSetup){
          var origSetup=inst.setup;inst.__lxbSetup=1;jwInst=inst;
          inst.setup=function(cfg){
            try{boostHls(cfg);}catch(e){}
            var res=origSetup.apply(this,arguments);
            try{if(inst.setControls)inst.setControls(false);}catch(e){}
            try{
              if(inst.on){
                var doSkip=function(){try{if(inst.skipAd)inst.skipAd();}catch(e){}};
                var hideUi=function(){try{if(inst.setControls)inst.setControls(false);}catch(e){}enforceHiddenUi(true);};
                inst.on('adPlay',doSkip);inst.on('adImpression',doSkip);inst.on('adStarted',doSkip);
                inst.on('ready',hideUi);inst.on('play',hideUi);inst.on('pause',hideUi);inst.on('buffer',hideUi);inst.on('seek',hideUi);inst.on('seeked',hideUi);inst.on('idle',hideUi);inst.on('complete',hideUi);
              }
            }catch(e){}
            enforceHiddenUi(true);
            return res;
          };
        }
        return inst;
      }
      function wrapJw(fn){
        if(typeof fn!=='function'||fn.__lxbWrapped)return fn;
        if(typeof Proxy==='function'){
          return new Proxy(fn,{
            apply:function(t,th,a){return patchJwInst(Reflect.apply(t,th,a));},
            get:function(t,k){if(k==='__lxbWrapped')return 1;return Reflect.get(t,k,t);},
            set:function(t,k,v){return Reflect.set(t,k,v,t);}
          });
        }
        var w=function(){return patchJwInst(fn.apply(this,arguments));};
        w.__lxbWrapped=1;
        try{Object.getOwnPropertyNames(fn).forEach(function(k){if(k==='length'||k==='name'||k==='prototype'||k==='arguments'||k==='caller')return;try{Object.defineProperty(w,k,{configurable:true,enumerable:true,get:function(){return fn[k];},set:function(v){fn[k]=v;}});}catch(e){}});}catch(e){}
        try{Object.defineProperty(w,'key',{configurable:true,enumerable:true,get:function(){return fn.key;},set:function(v){fn.key=v;}});}catch(e){}
        return w;
      }
      try{
        var _jw=window.jwplayer;
        if(typeof _jw==='function')_jw=wrapJw(_jw);
        Object.defineProperty(window,'jwplayer',{configurable:true,get:function(){return _jw;},set:function(v){_jw=wrapJw(v);}});
      }catch(e){}
      function findHlsInJw(jw){
        if(hlsInst&&Array.isArray(hlsInst.levels)&&hlsInst.levels.length)return hlsInst;
        if(!jw||typeof jw!=='object')return hlsInst;
        try{
          var q=[];if(typeof jw.getProvider==='function'){var pv=jw.getProvider();if(pv)q.push(pv);}q.push(jw);
          var seen=[],depth=0;
          while(q.length&&depth<2){
            var nxt=[];depth++;
            for(var qi=0;qi<q.length;qi++){
              var o=q[qi];if(!o||typeof o!=='object'||seen.indexOf(o)>=0)continue;seen.push(o);
              if(Array.isArray(o.levels)&&o.levels.length){hlsInst=o;return o;}
              var ks=Object.keys(o);
              for(var ki=0;ki<ks.length&&ki<50;ki++){
                var k=ks[ki];if(k==='window'||k==='document'||k==='parent'||k==='top'||k==='self'||k==='el'||k==='container')continue;
                try{var v=o[k];if(v&&typeof v==='object'&&!v.nodeType){if(Array.isArray(v.levels)&&v.levels.length){hlsInst=v;return v;}if(depth<2&&nxt.length<30)nxt.push(v);}}catch(e2){}
              }
            }
            q=nxt;
          }
        }catch(e){}
        return hlsInst;
      }
      function postNative(obj){
        try{if(window.webkit&&window.webkit.messageHandlers&&window.webkit.messageHandlers.luxubu3d)window.webkit.messageHandlers.luxubu3d.postMessage(obj);}catch(e){}
      }
      function getVid(){
        var vs=document.querySelectorAll('video'),best=null,area=0;
        for(var i=0;i<vs.length;i++){
          var v=vs[i],r=v.getBoundingClientRect(),a=r.width*r.height;
          if(!v.__lxbPoster){
            v.__lxbPoster=1;
            try{
              v.setAttribute('poster',BLK_POSTER);v.removeAttribute('controls');v.controls=false;v.playsInline=true;v.setAttribute('playsinline','');v.setAttribute('webkit-playsinline','');v.style.background='#000';
              var evs=['play','pause','seeking','seeked','waiting','stalled','ended','loadedmetadata','loadeddata','canplay','emptied'];
              for(var ei=0;ei<evs.length;ei++){v.addEventListener(evs[ei],function(){enforceHiddenUi(false);},true);}
              v.addEventListener('playing',report);v.addEventListener('loadeddata',report);v.addEventListener('pause',report);v.addEventListener('seeked',report);
            }catch(e){}
          }
          if(v.readyState>0||v.src||a>=area){best=v;area=a;}
        }
        return best;
      }
      function skipAds(){
        try{
          var jw=findJw();
          if(jw&&typeof jw.skipAd==='function'&&document.querySelector('.jw-flag-ads')){jw.skipAd();}
          var b=document.querySelector('.jw-skip.jw-skippable,.jw-skip-icon,.ytp-ad-skip-button');if(b)b.click();
          var rv=document.getElementById('resumeOverlay');if(rv&&!rv.hidden){var rb=rv.querySelector('button');if(rb)rb.click();rv.hidden=true;}
        }catch(e){}
      }
      function tryJwKick(jw){
        if(!wantPlay||!jw||jwPlayTried>=25)return;
        var nowMs=Date.now();if(nowMs-lastJwPlayAt<900)return;
        try{var st=jw.getState&&jw.getState();if(st==='playing'){jwPlayTried=0;return;}if(st==='idle'||st==='paused'){lastJwPlayAt=nowMs;jwPlayTried++;jw.play(true);}}catch(e){}
      }
      function collectLevels(jw){
        var lvls=[],curLvl=-1;
        try{
          if(jw&&jw.getQualityLevels){
            var ql=jw.getQualityLevels()||[];
            var realCount=0;
            for(var i=0;i<ql.length;i++){if((ql[i].height||0)>0||(ql[i].width||0)>0||(ql[i].bitrate||0)>0||(ql[i].label&&!/^auto$/i.test(ql[i].label)))realCount++;}
            if(ql.length>=2&&realCount>=1){
              for(var j=0;j<ql.length;j++){var q=ql[j];lvls.push(q.label||(q.height?(q.height+'p'):(j===0?'Tự động':('Mức '+(j+1)))));}
              if(jw.getCurrentQuality)curLvl=jw.getCurrentQuality();
            }
          }
        }catch(e){}
        if(lvls.length<2){
          findHlsInJw(jw);
          if(hlsInst&&Array.isArray(hlsInst.levels)&&hlsInst.levels.length>=2){
            lvls=['Tự động'];
            for(var k=0;k<hlsInst.levels.length;k++){var hl=hlsInst.levels[k];lvls.push(hl.height?(hl.height+'p'):(hl.bitrate?(Math.round(hl.bitrate/1000)+'k'):('Mức '+(k+1))));}
            curLvl=(typeof hlsInst.currentLevel==='number')?(hlsInst.currentLevel+1):0;
          }
        }
        return {lvls:lvls,curLvl:curLvl};
      }
      function report(){
        try{
          var v=getVid(),jw=findJw();
          if(!v){tryJwKick(jw);return;}
          v.playsInline=true;v.setAttribute('playsinline','');v.setAttribute('webkit-playsinline','');v.controls=false;
          if(wantPlay&&v.paused&&!v.ended){
            tryJwKick(jw);
            if(v.readyState>=2){v.play().catch(function(){});}
          }else if(!v.paused&&v.currentTime>0.2){jwPlayTried=0;}
          var ql=collectLevels(jw);
          var hasFrame=(v.videoWidth||0)>0&&v.readyState>=2&&(!v.paused||(v.currentTime||0)>0.05);
          postNative({type:'state',t:isFinite(v.currentTime)?v.currentTime:0,d:isFinite(v.duration)?v.duration:0,
            paused:!!v.paused,ended:!!v.ended,buffering:v.readyState<3&&!v.paused,hasFrame:!!hasFrame,
            vw:v.videoWidth||0,vh:v.videoHeight||0,rate:v.playbackRate||1,levels:ql.lvls,currentLevel:ql.curLvl});
        }catch(e){}
      }
      function execCmd(cmd,val){
        var v=getVid(),jw=findJw();
        if(!v&&cmd!=='fit')return;
        if(cmd==='play'){wantPlay=true;v.play().catch(function(){});}
        else if(cmd==='pause'){wantPlay=false;v.pause();}
        else if(cmd==='toggle'){if(v.paused){wantPlay=true;v.play().catch(function(){});}else{wantPlay=false;v.pause();}}
        else if(cmd==='seek'){var t=Number(val)||0;if(isFinite(v.duration)&&v.duration>0)t=Math.max(0,Math.min(v.duration-0.5,t));v.currentTime=t;}
        else if(cmd==='rate'){v.playbackRate=Number(val)||1;}
        else if(cmd==='fit'){curFit=String(val||'contain');document.documentElement.style.setProperty('--lxb-fit',curFit);}
        else if(cmd==='quality'){
          var qIdx=Number(val);
          try{
            if(jw&&jw.getQualityLevels&&(jw.getQualityLevels()||[]).length>=2&&jw.setCurrentQuality){jw.setCurrentQuality(qIdx);}
            else if(hlsInst&&Array.isArray(hlsInst.levels)&&hlsInst.levels.length>=2){hlsInst.currentLevel=(qIdx<=0)?-1:(qIdx-1);}
          }catch(e){}
        }
        report();
      }
      window.__luxubu3dCmd=execCmd;
      window.addEventListener('message',function(ev){var d=ev&&ev.data;if(d&&d.luxubu3d==='cmd')execCmd(d.cmd,d.val);});
      setInterval(function(){skipAds();enforceHiddenUi(false);report();},400);
    })();
    """

    // MARK: - Precompiled Regex Constants

    private static let anchorRe = try! NSRegularExpression(pattern: #"<a\b([^>]*href="([^"]+)"[^>]*)>([\s\S]*?)</a>"#, options: .caseInsensitive)
    private static let serverBtnRe = try! NSRegularExpression(pattern: #"<([a-z0-9]+)\b[^>]*data-type="([^"]+)"[^>]*>([\s\S]*?)</\1>"#, options: .caseInsensitive)
    private static let activePidRe = try! NSRegularExpression(pattern: #"<a\b[^>]*class="[^"]*\bactive\b[^"]*"[^>]*data-post-id="(\d+)""#, options: .caseInsensitive)
    private static let movieInfoIdRe = try! NSRegularExpression(pattern: #"MovieInfo\s*=\s*\{\s*id:\s*(\d+)"#)
    private static let anyPidRe = try! NSRegularExpression(pattern: #"data-post-id="(\d+)""#, options: .caseInsensitive)
    private static let activeEpRe = try! NSRegularExpression(pattern: #"<a\b[^>]*class="[^"]*\bactive\b[^"]*"[^>]*data-ep="([^"]+)""#, options: .caseInsensitive)
    private static let anyEpRe = try! NSRegularExpression(pattern: #"data-ep="([^"]+)""#, options: .caseInsensitive)
    private static let anySvRe = try! NSRegularExpression(pattern: #"data-sv="(\d+)""#, options: .caseInsensitive)
    private static let pathSvRe = try! NSRegularExpression(pattern: #"-sv(\d+)\.html"#, options: .caseInsensitive)
    private static let pathEpSlugRe = try! NSRegularExpression(pattern: #"(tap-[a-z0-9._-]+?)(?:-sv\d+)?(?:\.html)?$"#, options: .caseInsensitive)
    private static let playerPhpRe = try! NSRegularExpression(pattern: #"url\s*:\s*['"]([^'"]*player\.php)['"]"#)
    private static let iframeSrcRe = try! NSRegularExpression(pattern: #"<iframe\b[^>]+src=["']([^"']+)["']"#, options: .caseInsensitive)
    private static let ogTitleRe = try! NSRegularExpression(pattern: #"<meta[^>]+property="og:title"[^>]+content="([^"]+)""#, options: .caseInsensitive)
    private static let ogImageRe = try! NSRegularExpression(pattern: #"<meta[^>]+property="og:image"[^>]+content="([^"]+)""#, options: .caseInsensitive)
    private static let h1Re = try! NSRegularExpression(pattern: #"<h1[^>]*>([\s\S]*?)</h1>"#, options: .caseInsensitive)
    private static let tagRe = try! NSRegularExpression(pattern: #"<[^>]+>"#)
    private static let whitespaceRe = try! NSRegularExpression(pattern: #"\s+"#)
    private static let epNumRe = try! NSRegularExpression(pattern: #"(\d+(?:\.\d+)?)"#)
    private static let pureNumRe = try! NSRegularExpression(pattern: #"^\d+(?:\.\d+)?$"#)
    private static let compositeSvTypeRe = try! NSRegularExpression(pattern: #"^sv(\d+):(.+)$"#, options: .caseInsensitive)
    private static let voiceoverPhraseRe = try! NSRegularExpression(pattern: #"(?:thuyet\s*minh|long\s*tieng|dubbed)"#, options: .caseInsensitive)
    private static let voiceoverTokenRe = try! NSRegularExpression(pattern: #"(?:^|[^a-z0-9])(?:tm|lt|dub)(?:[^a-z0-9]|$)"#, options: .caseInsensitive)
    private static let voiceoverTypeSuffixRe = try! NSRegularExpression(
        pattern: #"(?:^|[^a-z])(?:tik|pro|vip(?:4k|2k|1080p?|720p?|hd|fhd|uhd)?|sv\d*|hd|fhd|uhd|4k|2k|1080p?|720p?)tm(?:$|[_-]|v\d|\d)"#,
        options: .caseInsensitive
    )
    private static let vietsubWordRe = try! NSRegularExpression(pattern: #"(?:^|[^a-z0-9])sub(?:[^a-z0-9]|$)"#, options: .caseInsensitive)
    private static let ltWordRe = try! NSRegularExpression(pattern: #"(?:^|[^a-z0-9])lt(?:[^a-z0-9]|$)"#, options: .caseInsensitive)
    private static let halimServerSplitRe = try! NSRegularExpression(pattern: #"(?=<div\b[^>]*class="[^"]*\bhalim-server\b)"#, options: .caseInsensitive)
    private static let halimServerNameRe = try! NSRegularExpression(pattern: #"<span\b[^>]*class="[^"]*\bhalim-server-name\b[^"]*"[^>]*>([\s\S]*?)</span>"#, options: .caseInsensitive)
    private static let articleBlockRe = try! NSRegularExpression(pattern: #"<article\b[^>]*>[\s\S]*?</article>"#, options: .caseInsensitive)
    private static let flwItemSplitRe = try! NSRegularExpression(pattern: #"(?=<div\b[^>]*class="[^"]*\bflw-item\b)"#, options: .caseInsensitive)
    private static let halimThumbRe = try! NSRegularExpression(pattern: #"<a\b[^>]*class="[^"]*halim-thumb[^"]*"[^>]*>"#, options: .caseInsensitive)
    private static let flwLinkRe = try! NSRegularExpression(pattern: #"<a\b[^>]*class="[^"]*(?:film-poster-ahref|dynamic-name)[^"]*"[^>]*>"#, options: .caseInsensitive)
    private static let hrefAttrRe = try! NSRegularExpression(pattern: #"\bhref="([^"]+)""#, options: .caseInsensitive)
    private static let titleAttrRe = try! NSRegularExpression(pattern: #"\btitle="([^"]+)""#, options: .caseInsensitive)
    private static let h2h3TitleRe = try! NSRegularExpression(pattern: #"<(?:h2|h3)\b[^>]*class="[^"]*(?:entry-title|film-name)[^"]*"[^>]*>([\s\S]*?)</(?:h2|h3)>"#, options: .caseInsensitive)
    private static let imgDataSrcRe = try! NSRegularExpression(pattern: #"<img\b[^>]*\bdata-(?:lazy-)?src="([^"]+)""#, options: .caseInsensitive)
    private static let imgSrcRe = try! NSRegularExpression(pattern: #"<img\b[^>]*\bsrc="([^"]+)""#, options: .caseInsensitive)
    private static let statusBadgeRe = try! NSRegularExpression(pattern: #"<(?:span|div)\b[^>]*class="[^"]*(?:\bstatus\b|tick-rate|\bepisode\b)[^"]*"[^>]*>([\s\S]*?)</(?:span|div)>"#, options: .caseInsensitive)

    private static let defaultSites: [Hh3dSiteInfo] = [
        Hh3dSiteInfo(id: "yanhh3d", name: "YanHH3D (4K)", origin: "https://yanhh3d.ee", listPath: "/yanhh3d-moi-cap-nhat"),
        Hh3dSiteInfo(id: "hoathinh3d", name: "HoatHinh3D (4K)", origin: "https://hoathinh3d.ee", listPath: "/moi-cap-nhat"),
        Hh3dSiteInfo(id: "hhkungfu", name: "HHKungFu (4K)", origin: "https://hhkungfu.ee", listPath: "/moi-cap-nhat"),
        Hh3dSiteInfo(id: "hhpanda", name: "HHPanda (4K)", origin: "https://hhpanda.st", listPath: "/moi-cap-nhat")
    ]

    private let lock = NSLock()
    private var _ticketUrl: String
    private var _forceGateway: Bool = false
    private var _blockedServerPatterns: [String] = ["tik*", "vip4k", "vip4ktm", "v1"]
    private var _blockedEmbedPatterns: [String] = ["streamfree.vip/embed/vt/"]
    private static let kBlockedServerPatternsKey = "lxb_hh3d_blocked_server_patterns_v1"
    private static let kBlockedEmbedPatternsKey = "lxb_hh3d_blocked_embed_patterns_v1"
    private static let kHh3dPolicyKey = "lxb_hh3d_player_policy_v1"
    private static let kNguoncPolicyKey = "lxb_nguonc_player_policy_v1"
    private var _hh3dPolicy: Hh3dRemotePlayerPolicy = .defaultHh3d
    private var _nguoncPolicy: Hh3dRemotePlayerPolicy = .defaultNguonc
    private var _cinemaOrigins: [String: String] = [
        "kk": "https://phimapi.com",
        "mam": "https://api.mamphim.site",
        "mamWeb": "https://mamphim.space",
        "vs": "https://vsmov.com"
    ]
    private var _fetchingHh3dAgentSha: String = ""
    private var _fetchingNguoncAgentSha: String = ""
    private var _nguoncOrigin: String
    private var _nguoncTicketUrl: String
    // Movie-keyed LRU cache (up to 32 movies, unlimited episodes per movie so 400-714+ ep series never evict Ep 1/2/3!)
    private var _nguoncMovieServers: [String: [String: [Hh3dServerOption]]] = [:]
    private var _nguoncMovieOrder: [String] = []
    private var _sites: [Hh3dSiteInfo]

    private let session: URLSession = {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 12
        cfg.timeoutIntervalForResource = 20
        return URLSession(configuration: cfg)
    }()

    private init() {
        self._sites = KeychainStore.shared.persistedHh3dSites ?? Self.defaultSites
        self._ticketUrl = KeychainStore.shared.persistedHh3dTicketUrl
        self._nguoncOrigin = KeychainStore.shared.persistedNguoncOrigin
        self._nguoncTicketUrl = KeychainStore.shared.persistedNguoncTicketUrl
        if let savedSrv = UserDefaults.standard.stringArray(forKey: Self.kBlockedServerPatternsKey), !savedSrv.isEmpty {
            self._blockedServerPatterns = Array(savedSrv.prefix(20))
        }
        if let savedEmb = UserDefaults.standard.stringArray(forKey: Self.kBlockedEmbedPatternsKey), !savedEmb.isEmpty {
            self._blockedEmbedPatterns = Array(savedEmb.prefix(20))
        }
        if let rawH = UserDefaults.standard.data(forKey: Self.kHh3dPolicyKey),
           let decH = try? JSONDecoder().decode(Hh3dRemotePlayerPolicy.self, from: rawH) {
            self._hh3dPolicy = decH
        }
        if let rawN = UserDefaults.standard.data(forKey: Self.kNguoncPolicyKey),
           let decN = try? JSONDecoder().decode(Hh3dRemotePlayerPolicy.self, from: rawN) {
            self._nguoncPolicy = decN
        }
        let savedOrigins = KeychainStore.shared.persistedCinemaOrigins
        for (k, v) in savedOrigins where (v.hasPrefix("https://") || v.hasPrefix("http://")) {
            self._cinemaOrigins[k] = v.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        }
    }

    // MARK: - 3-Layer Remote Player Policy (Cinema 8 NguonC + PHIM TU TIÊN HH3D)

    public static func isDirectTopLevelEmbed(embedUrl: String, isNguonc: Bool) -> Bool {
        let treatAsNguonc = isNguonc || embedUrl.lowercased().contains("streamc.xyz")
        return Hh3dResolver.shared.effectivePlayerPolicy(isNguonc: treatAsNguonc).embedMode == "direct_top"
    }

    public func effectivePlayerPolicy(isNguonc: Bool) -> Hh3dRemotePlayerPolicy {
        lock.lock(); defer { lock.unlock() }
        return isNguonc ? _nguoncPolicy : _hh3dPolicy
    }

    public func isNativeHlsForced(isNguonc: Bool) -> Bool {
        effectivePlayerPolicy(isNguonc: isNguonc).embedMode == "native_hls"
    }

    public func effectiveReferrerPolicy(embedUrl: String, isNguonc: Bool) -> String {
        let treatAsNguonc = isNguonc || embedUrl.lowercased().contains("streamc.xyz")
        let rp = effectivePlayerPolicy(isNguonc: treatAsNguonc).referrerPolicy
        return rp.isEmpty ? (treatAsNguonc ? "origin" : "unsafe-url") : rp
    }

    public func effectiveAgentPatchJs(isNguonc: Bool) -> String {
        let pol = effectivePlayerPolicy(isNguonc: isNguonc)
        guard !pol.agentPatchJs.isEmpty, !pol.agentPatchSha256.isEmpty else { return "" }
        let digest = SHA256.hash(data: Data(pol.agentPatchJs.utf8))
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        return hex.caseInsensitiveCompare(pol.agentPatchSha256) == .orderedSame ? pol.agentPatchJs : ""
    }

    public func matchesTrustedEmbedHost(url: URL, isNguonc: Bool) -> Bool {
        let host = (url.host ?? "").lowercased()
        guard !host.isEmpty else { return false }
        let pol = effectivePlayerPolicy(isNguonc: isNguonc)
        for pat in pol.embedHostPatterns {
            let clean = pat.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if !clean.isEmpty && (host == clean || host.hasSuffix("." + clean) || host.contains(clean)) {
                return true
            }
        }
        return false
    }

    public func updateCinemaOrigins(_ map: [String: String]) {
        lock.lock()
        for (k, v) in map {
            let clean = v.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            if clean.hasPrefix("https://") || clean.hasPrefix("http://") {
                _cinemaOrigins[k] = clean
            }
        }
        lock.unlock()
    }

    public func currentCinemaOrigin(_ key: String, fallback: String) -> String {
        lock.lock(); defer { lock.unlock() }
        if let v = _cinemaOrigins[key], !v.isEmpty { return v }
        return fallback
    }

    private func parsePolicy(_ raw: [String: Any], defaults: Hh3dRemotePlayerPolicy, previous: Hh3dRemotePlayerPolicy) -> Hh3dRemotePlayerPolicy {
        var out = defaults
        if let em = (raw["embedMode"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
           ["iframe_html", "iframe_script", "direct_top", "native_hls"].contains(em) {
            out.embedMode = em
        }
        if let rp = (raw["referrerPolicy"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
           ["origin", "unsafe-url", "no-referrer", "strict-origin-when-cross-origin"].contains(rp) {
            out.referrerPolicy = rp
        }
        if let pats = raw["embedHostPatterns"] as? [Any] {
            let clean = pats.compactMap { ($0 as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
                .filter { !$0.isEmpty }
            if !clean.isEmpty { out.embedHostPatterns = Array(clean.prefix(16)) }
        }
        if let af = raw["autoFallbackHls"] as? Bool {
            out.autoFallbackHls = af
        }
        if let ts = (raw["fallbackTimeoutSec"] as? Int) ?? (raw["fallbackTimeoutSec"] as? NSNumber)?.intValue {
            out.fallbackTimeoutSec = max(5, min(45, ts))
        }
        let ver = ((raw["agentPatchVersion"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let sha = ((raw["agentPatchSha256"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        out.agentPatchVersion = ver
        out.agentPatchSha256 = sha
        if !sha.isEmpty && sha == previous.agentPatchSha256 && !previous.agentPatchJs.isEmpty {
            out.agentPatchJs = previous.agentPatchJs
        } else {
            out.agentPatchJs = ""
        }
        return out
    }

    private func scheduleAgentPatchFetchIfNeeded(isNguonc: Bool) {
        lock.lock()
        let pol = isNguonc ? _nguoncPolicy : _hh3dPolicy
        let ticket = isNguonc ? _nguoncTicketUrl : _ticketUrl
        let expectedSha = pol.agentPatchSha256
        let alreadyHave = !expectedSha.isEmpty && !pol.agentPatchJs.isEmpty
        let inFlightSha = isNguonc ? _fetchingNguoncAgentSha : _fetchingHh3dAgentSha
        if expectedSha.count != 64 || alreadyHave || inFlightSha == expectedSha || ticket.isEmpty {
            lock.unlock()
            return
        }
        if isNguonc { _fetchingNguoncAgentSha = expectedSha } else { _fetchingHh3dAgentSha = expectedSha }
        lock.unlock()

        Task(priority: .utility) {
            await self.fetchAndVerifyAgentPatch(isNguonc: isNguonc, expectedSha: expectedSha, ticketUrl: ticket)
        }
    }

    private func fetchAndVerifyAgentPatch(isNguonc: Bool, expectedSha: String, ticketUrl: String) async {
        defer {
            lock.lock()
            if isNguonc {
                if _fetchingNguoncAgentSha == expectedSha { _fetchingNguoncAgentSha = "" }
            } else {
                if _fetchingHh3dAgentSha == expectedSha { _fetchingHh3dAgentSha = "" }
            }
            lock.unlock()
        }
        guard var comps = URLComponents(string: ticketUrl),
              let existing = comps.queryItems,
              existing.contains(where: { $0.name == "sig" }) else { return }
        comps.path = isNguonc ? "/getlink/nguonc-fallback.php" : "/getlink/hh3d-fallback.php"
        var items = existing
        items.append(URLQueryItem(name: "mode", value: "agent"))
        comps.queryItems = items
        guard let url = comps.url else { return }

        var req = URLRequest(url: url)
        req.timeoutInterval = 12
        let devId = KeychainStore.shared.getOrCreateDeviceId()
        let tok = await BackendClient.shared.currentToken()
        req.setValue(devId, forHTTPHeaderField: "X-Device")
        if !tok.isEmpty { req.setValue(tok, forHTTPHeaderField: "X-Access-Token") }
        AppProofSigner.shared.sign(request: &req, deviceId: devId)

        guard let (data, resp) = try? await session.data(for: req),
              let http = resp as? HTTPURLResponse, http.statusCode == 200,
              data.count > 0 && data.count <= 65_536,
              let js = String(data: data, encoding: .utf8) else { return }

        let digest = SHA256.hash(data: Data(js.utf8))
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        guard hex.caseInsensitiveCompare(expectedSha) == .orderedSame else { return }

        lock.lock()
        if isNguonc {
            if _nguoncPolicy.agentPatchSha256 == expectedSha {
                _nguoncPolicy.agentPatchJs = js
                if let enc = try? JSONEncoder().encode(_nguoncPolicy) {
                    UserDefaults.standard.set(enc, forKey: Self.kNguoncPolicyKey)
                }
            }
        } else {
            if _hh3dPolicy.agentPatchSha256 == expectedSha {
                _hh3dPolicy.agentPatchJs = js
                if let enc = try? JSONEncoder().encode(_hh3dPolicy) {
                    UserDefaults.standard.set(enc, forKey: Self.kHh3dPolicyKey)
                }
            }
        }
        lock.unlock()
    }

    public func buildNguoncHlsFallbackUrl(embedUrl: String, activeHost: String, proxy: Bool = true) -> String? {
        let cleanEmbed = embedUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanEmbed.isEmpty else { return nil }
        lock.lock()
        let ticket = _nguoncTicketUrl.isEmpty ? _ticketUrl : _nguoncTicketUrl
        lock.unlock()
        if !ticket.isEmpty,
           var comps = URLComponents(string: ticket),
           let existing = comps.queryItems,
           existing.contains(where: { $0.name == "sig" }) {
            comps.path = "/getlink/nguonc-fallback.php"
            var items = existing
            items.append(URLQueryItem(name: "mode", value: "hls"))
            items.append(URLQueryItem(name: "embed", value: cleanEmbed))
            if proxy { items.append(URLQueryItem(name: "proxy", value: "1")) }
            comps.queryItems = items
            if let s = comps.string { return s }
        }
        let host = activeHost.isEmpty ? BackendClient.primaryHost : activeHost
        var comps = URLComponents()
        comps.scheme = "https"
        comps.host = host
        comps.path = "/getlink/nguonc-fallback.php"
        var items = [
            URLQueryItem(name: "mode", value: "hls"),
            URLQueryItem(name: "embed", value: cleanEmbed)
        ]
        if proxy { items.append(URLQueryItem(name: "proxy", value: "1")) }
        comps.queryItems = items
        return comps.string
    }

    public func resolveHh3dNativeHlsUrl(title: String, epName: String?, rawItemUrl: String, preferDub: Bool = false) async -> String? {
        let query = SubtitleSanitizer.extractFallbackSearchQuery(title)
        let epNum = Self.extractEpisodeNumber(epName: epName, rawUrl: rawItemUrl)
        lock.lock()
        let ticket = _ticketUrl
        lock.unlock()

        let activeHost = await BackendClient.shared.currentActiveHost()
        var comps: URLComponents
        if !ticket.isEmpty, let tc = URLComponents(string: ticket), (tc.queryItems ?? []).contains(where: { $0.name == "sig" }) {
            comps = tc
        } else {
            comps = URLComponents()
            comps.scheme = "https"
            comps.host = activeHost.isEmpty ? BackendClient.primaryHost : activeHost
            comps.queryItems = []
        }
        comps.path = "/getlink/hh3d-fallback.php"
        var items = comps.queryItems ?? []
        items.append(URLQueryItem(name: "mode", value: "direct"))
        if !query.isEmpty { items.append(URLQueryItem(name: "title", value: query)) }
        if let n = epNum {
            let epStr = (abs(n - n.rounded()) < 0.001) ? String(Int(n.rounded())) : String(n)
            items.append(URLQueryItem(name: "ep", value: epStr))
        }
        items.append(URLQueryItem(name: "dub", value: preferDub ? "1" : "0"))
        comps.queryItems = items
        guard let url = comps.url else { return nil }

        var req = URLRequest(url: url)
        req.timeoutInterval = 11
        let devId = KeychainStore.shared.getOrCreateDeviceId()
        let tok = await BackendClient.shared.currentToken()
        req.setValue(devId, forHTTPHeaderField: "X-Device")
        if !tok.isEmpty { req.setValue(tok, forHTTPHeaderField: "X-Access-Token") }
        AppProofSigner.shared.sign(request: &req, deviceId: devId)

        guard let (data, resp) = try? await session.data(for: req),
              let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              (obj["ok"] as? Bool) == true,
              let directUrl = (obj["url"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
              directUrl.lowercased().hasPrefix("http") else {
            return nil
        }
        return directUrl
    }

    public static func buildDirectAnchorHostHtml(embedUrl: String) -> String {
        let safeHref = embedUrl
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
        return """
        <!doctype html><html><head><meta charset="utf-8">
        <meta name="referrer" content="origin">
        <meta name="viewport" content="width=device-width,initial-scale=1,maximum-scale=1,viewport-fit=cover">
        <style>html,body{margin:0;padding:0;width:100%;height:100%;background:#000;overflow:hidden}</style>
        </head><body>
        <a id="g" href="\(safeHref)" referrerpolicy="origin" style="position:fixed;inset:0;opacity:0"></a>
        <script>setTimeout(function(){var a=document.getElementById('g');if(a)a.click();},15);</script>
        </body></html>
        """
    }

    // MARK: - Dynamic Admin Configuration

    public func configuredSites() -> [Hh3dSiteInfo] {
        lock.lock(); defer { lock.unlock() }
        return _sites
    }

    public func updateTicketUrl(_ url: String) {
        let clean = url.trimmingCharacters(in: .whitespacesAndNewlines)
        let valid = clean.hasPrefix("https://") ? clean : ""
        lock.lock()
        _ticketUrl = valid
        lock.unlock()
        KeychainStore.shared.persistedHh3dTicketUrl = valid
        scheduleAgentPatchFetchIfNeeded(isNguonc: false)
    }

    public func updateConfig(_ cfg: [String: Any]?) {
        guard let cfg else { return }
        lock.lock()
        if let fg = cfg["forceGateway"] as? Bool {
            _forceGateway = fg
        }
        if let rawPol = cfg["playerPolicy"] as? [String: Any] {
            let nextPol = parsePolicy(rawPol, defaults: .defaultHh3d, previous: _hh3dPolicy)
            _hh3dPolicy = nextPol
            if let enc = try? JSONEncoder().encode(nextPol) {
                UserDefaults.standard.set(enc, forKey: Self.kHh3dPolicyKey)
            }
        }
        if let rawSrv = cfg["blockedServerPatterns"] as? [Any] {
            let parsed = rawSrv.compactMap { ($0 as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
                .filter { !$0.isEmpty }
            if !parsed.isEmpty {
                let capped = Array(parsed.prefix(20))
                _blockedServerPatterns = capped
                UserDefaults.standard.set(capped, forKey: Self.kBlockedServerPatternsKey)
            }
        }
        if let rawEmb = cfg["blockedEmbedPatterns"] as? [Any] {
            let parsed = rawEmb.compactMap { ($0 as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
                .filter { !$0.isEmpty }
            if !parsed.isEmpty {
                let capped = Array(parsed.prefix(20))
                _blockedEmbedPatterns = capped
                UserDefaults.standard.set(capped, forKey: Self.kBlockedEmbedPatternsKey)
            }
        }
        lock.unlock()
        scheduleAgentPatchFetchIfNeeded(isNguonc: false)

        guard let rawSites = cfg["sites"] as? [[String: Any]] else { return }
        var nextSites: [Hh3dSiteInfo] = []
        var seenIds = Set<String>()
        for s in rawSites {
            guard let rawId = s["id"] as? String,
                  let rawOrig = s["origin"] as? String else { continue }
            let id = rawId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let origin = rawOrig.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            guard !id.isEmpty, (origin.hasPrefix("https://") || origin.hasPrefix("http://")), seenIds.insert(id).inserted else { continue }
            let name = ((s["name"] as? String) ?? id).trimmingCharacters(in: .whitespacesAndNewlines)
            let listPath = ((s["listPath"] as? String) ?? "/moi-cap-nhat").trimmingCharacters(in: .whitespacesAndNewlines)
            nextSites.append(Hh3dSiteInfo(id: id, name: name.isEmpty ? id : name, origin: origin, listPath: listPath.isEmpty ? "/moi-cap-nhat" : listPath))
        }
        guard !nextSites.isEmpty else { return }
        lock.lock()
        // Full replacement: removed Admin sites are immediately deleted!
        _sites = nextSites
        lock.unlock()
        KeychainStore.shared.persistedHh3dSites = nextSites
    }

    public func isForceGatewayEnabled() -> Bool {
        lock.lock(); defer { lock.unlock() }
        return _forceGateway
    }

    public func currentBlockedServerPatterns() -> [String] {
        lock.lock(); defer { lock.unlock() }
        return _blockedServerPatterns
    }

    public func currentBlockedEmbedPatterns() -> [String] {
        lock.lock(); defer { lock.unlock() }
        return _blockedEmbedPatterns
    }

    public func updateNguoncTicketUrl(_ url: String) {
        let clean = url.trimmingCharacters(in: .whitespacesAndNewlines)
        let valid = clean.hasPrefix("https://") ? clean : ""
        lock.lock()
        _nguoncTicketUrl = valid
        lock.unlock()
        KeychainStore.shared.persistedNguoncTicketUrl = valid
        scheduleAgentPatchFetchIfNeeded(isNguonc: true)
    }

    public func updateNguoncConfig(_ cfg: [String: Any]?) {
        guard let cfg else { return }
        var changedOrigin: String? = nil
        lock.lock()
        if let orig = cfg["origin"] as? String {
            let clean = orig.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            if clean.hasPrefix("https://") || clean.hasPrefix("http://") {
                _nguoncOrigin = clean
                changedOrigin = clean
            }
        }
        if let rawPol = cfg["playerPolicy"] as? [String: Any] {
            let nextPol = parsePolicy(rawPol, defaults: .defaultNguonc, previous: _nguoncPolicy)
            _nguoncPolicy = nextPol
            if let enc = try? JSONEncoder().encode(nextPol) {
                UserDefaults.standard.set(enc, forKey: Self.kNguoncPolicyKey)
            }
        }
        lock.unlock()
        if let clean = changedOrigin {
            KeychainStore.shared.persistedNguoncOrigin = clean
        }
        scheduleAgentPatchFetchIfNeeded(isNguonc: true)
    }

    public func currentNguoncOrigin() -> String {
        lock.lock(); defer { lock.unlock() }
        return _nguoncOrigin
    }

    public func buildFallbackUrl(mode: String, siteId: String, targetUrl: String, serverType: String = "") -> String? {
        lock.lock()
        let ticket = _ticketUrl
        lock.unlock()
        guard !ticket.isEmpty, !targetUrl.isEmpty,
              (mode == "episodes" || mode == "resolve"),
              var comps = URLComponents(string: ticket),
              let existing = comps.queryItems,
              existing.contains(where: { $0.name == "sig" }) else { return nil }
        comps.path = "/getlink/hh3d-fallback.php"
        var items = existing
        items.append(URLQueryItem(name: "mode", value: mode))
        if !siteId.isEmpty { items.append(URLQueryItem(name: "site", value: siteId.lowercased())) }
        if mode == "episodes" {
            items.append(URLQueryItem(name: "movie", value: targetUrl))
        } else {
            items.append(URLQueryItem(name: "ep", value: targetUrl))
            if !serverType.isEmpty { items.append(URLQueryItem(name: "type", value: serverType)) }
        }
        comps.queryItems = items
        return comps.string
    }

    public func buildNguoncFallbackUrl(mode: String, paramValue: String) -> String? {
        lock.lock()
        let ticket = _nguoncTicketUrl
        lock.unlock()
        guard !ticket.isEmpty, !paramValue.isEmpty,
              (mode == "episodes" || mode == "search"),
              var comps = URLComponents(string: ticket),
              let existing = comps.queryItems,
              existing.contains(where: { $0.name == "sig" }) else { return nil }
        comps.path = "/getlink/nguonc-fallback.php"
        var items = existing
        items.append(URLQueryItem(name: "mode", value: mode))
        items.append(URLQueryItem(name: mode == "episodes" ? "slug" : "q", value: paramValue))
        comps.queryItems = items
        return comps.string
    }

    public static func isWatchUrl(_ raw: String?) -> Bool {
        guard let s = raw?.lowercased() else { return false }
        return s.contains("hh3d.luxubu.local/watch") || s.contains("/getlink/hh3d-watch") || isNguoncWatchUrl(s)
    }

    public static func isNguoncWatchUrl(_ raw: String?) -> Bool {
        guard let s = raw?.lowercased() else { return false }
        return s.contains("nguonc.luxubu.local/watch") || s.contains("/getlink/nguonc-watch")
    }

    public static func isNguoncEpisodeUrl(_ raw: String?) -> Bool {
        guard let s = raw?.lowercased() else { return false }
        return s.contains("nguonc.luxubu.local/ep") || isNguoncWatchUrl(s)
    }

    public static func isEpisodeUrl(_ raw: String?) -> Bool {
        guard let s = raw?.lowercased() else { return false }
        return s.contains("hh3d.luxubu.local/ep") || s.contains("nguonc.luxubu.local/ep") || isWatchUrl(s)
    }

    // MARK: - Server Priority & Halim Multi-Tab Composite Servers

    public static func isVietnameseVoiceoverOrDubbed(_ raw: String) -> Bool {
        let ascii = SubtitleSanitizer.foldAsciiLower(raw)
        guard !ascii.isEmpty else { return false }
        let ns = ascii as NSString
        let full = NSRange(location: 0, length: ns.length)
        if voiceoverPhraseRe.firstMatch(in: ascii, range: full) != nil { return true }
        if voiceoverTokenRe.firstMatch(in: ascii, range: full) != nil { return true }
        if voiceoverTypeSuffixRe.firstMatch(in: ascii, range: full) != nil { return true }
        return false
    }

    private static func isVietsubClean(_ raw: String) -> Bool {
        let ascii = SubtitleSanitizer.foldAsciiLower(raw)
        guard !ascii.isEmpty else { return false }
        if ascii.contains("vietsub") || ascii.contains("viet sub") || ascii.contains("phu de") { return true }
        let ns = ascii as NSString
        return vietsubWordRe.firstMatch(in: ascii, range: NSRange(location: 0, length: ns.length)) != nil
    }

    private static func normalizeSectionAudioDisplay(_ sectionName: String, isDub: Bool) -> String {
        let ascii = SubtitleSanitizer.foldAsciiLower(sectionName)
        if isDub {
            let ns = ascii as NSString
            if ascii.contains("long tieng") || ascii.contains("longtieng")
                || ltWordRe.firstMatch(in: ascii, range: NSRange(location: 0, length: ns.length)) != nil {
                return "Lồng tiếng"
            }
            return "Thuyết minh"
        }
        if isVietsubClean(sectionName) { return "Vietsub" }
        let cleaned = sectionName.trimmingCharacters(in: CharacterSet(charactersIn: "#: ").union(.whitespacesAndNewlines))
        return cleaned.isEmpty ? "Mặc định" : cleaned
    }

    /// Sticky cross-episode server matching: exact match, composite `svN:base` -> `base`, and `emb:<label>|...` by label!
    public static func pickPreferredServerType(_ servers: [Hh3dServerOption], requested: String) -> String {
        let req = requested.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !servers.isEmpty else { return req.isEmpty ? "pro" : req }
        if !req.isEmpty {
            if let exact = servers.first(where: { $0.type.caseInsensitiveCompare(req) == .orderedSame }) {
                return exact.type
            }
            if let colon = req.firstIndex(of: ":"), req.index(after: colon) < req.endIndex {
                let baseType = String(req[req.index(after: colon)...])
                if let matchBase = servers.first(where: { $0.type.caseInsensitiveCompare(baseType) == .orderedSame }) {
                    return matchBase.type
                }
                if let matchCompositeBase = servers.first(where: { s in
                    guard let sc = s.type.firstIndex(of: ":"), s.type.index(after: sc) < s.type.endIndex else { return false }
                    return String(s.type[s.type.index(after: sc)...]).caseInsensitiveCompare(baseType) == .orderedSame
                }) {
                    return matchCompositeBase.type
                }
            }
            if req.lowercased().hasPrefix("emb:") {
                let afterPrefix = String(req.dropFirst(4))
                let prefLabel = afterPrefix.components(separatedBy: "|").first?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                if !prefLabel.isEmpty {
                    if let matchLabel = servers.first(where: { $0.label.caseInsensitiveCompare(prefLabel) == .orderedSame }) {
                        return matchLabel.type
                    }
                    let wantDub = isVietnameseVoiceoverOrDubbed(prefLabel)
                    let wantSub = isVietsubClean(prefLabel)
                    if wantDub, let dub = servers.first(where: { isVietnameseVoiceoverOrDubbed($0.label) }) {
                        return dub.type
                    }
                    if wantSub, let sub = servers.first(where: { isVietsubClean($0.label) }) {
                        return sub.type
                    }
                }
            }
        }
        var bestType = ""
        var bestDead = Int.max
        var bestAudio = Int.max
        var bestHealth = Int.max
        for s in servers where !s.type.isEmpty {
            let health = serverHealthRank(type: s.type, label: s.label)
            let isDead = health >= 2 ? 1 : 0
            let audio = (isVietnameseVoiceoverOrDubbed(s.label) || isVietnameseVoiceoverOrDubbed(s.type)) ? 0 : 1
            if isDead < bestDead || (isDead == bestDead && (audio < bestAudio || (audio == bestAudio && health < bestHealth))) {
                bestDead = isDead
                bestAudio = audio
                bestHealth = health
                bestType = s.type
            }
        }
        return bestType.isEmpty ? servers[0].type : bestType
    }

    private static let v2WordRe = try! NSRegularExpression(pattern: #"(?:^|[^a-z0-9])v2(?:[^a-z0-9]|$)"#, options: .caseInsensitive)
    private static let v1WordRe = try! NSRegularExpression(pattern: #"(?:^|[^a-z0-9])v1(?:[^a-z0-9]|$)"#, options: .caseInsensitive)

    private static func matchesServerPattern(baseType: String, normLabel: String, rawPattern: String) -> Bool {
        let pat = rawPattern.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !pat.isEmpty else { return false }
        if pat.hasSuffix("*") && !pat.hasPrefix("*") {
            let prefix = String(pat.dropLast())
            return !prefix.isEmpty && baseType.hasPrefix(prefix)
        }
        if pat.hasPrefix("*") && !pat.hasSuffix("*") {
            let suffix = String(pat.dropFirst())
            return !suffix.isEmpty && (baseType.hasSuffix(suffix) || normLabel.hasSuffix(suffix))
        }
        if baseType == pat { return true }
        let escaped = NSRegularExpression.escapedPattern(for: pat)
        if let re = try? NSRegularExpression(pattern: "(?:^|[^a-z0-9])\(escaped)(?:[^a-z0-9]|$)", options: .caseInsensitive) {
            let ns = normLabel as NSString
            return re.firstMatch(in: normLabel, range: NSRange(location: 0, length: ns.length)) != nil
        }
        return false
    }

    public static func isBlockedServer(type: String, label: String) -> Bool {
        var t = type.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if t.hasPrefix("sv"), let colon = t.firstIndex(of: ":") {
            t = String(t[t.index(after: colon)...])
        }
        let lbl = SubtitleSanitizer.foldAsciiLower(label)
        for pat in shared.currentBlockedServerPatterns() {
            if matchesServerPattern(baseType: t, normLabel: lbl, rawPattern: pat) {
                return true
            }
        }
        return false
    }

    public static func isBlockedEmbedUrl(_ url: String) -> Bool {
        let low = url.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !low.isEmpty else { return false }
        for pat in shared.currentBlockedEmbedPatterns() where !pat.isEmpty {
            if low.contains(pat) { return true }
        }
        return false
    }

    /// Scores 3D stream server reliability (lower is better):
    ///   0 = V2 / pro servers (streamfree.vip/embed/v/ — stable HLS)
    ///   1 = Neutral / other servers (NguonC, generic embeds)
    ///   2 = V1 / tik* servers (streamfree.vip/embed/vt/ — TikTok CDN, frequent 404/hangs)
    public static func serverHealthRank(type: String, label: String) -> Int {
        var t = type.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if t.hasPrefix("sv"), let colon = t.firstIndex(of: ":") {
            t = String(t[t.index(after: colon)...])
        }
        let lbl = SubtitleSanitizer.foldAsciiLower(label)
        let lns = lbl as NSString
        if isBlockedServer(type: type, label: label) {
            return 2
        }
        if t == "pro" || t == "pro_tm" || t.hasPrefix("pro_") || t.hasPrefix("pro-")
            || t.hasSuffix("v2") || t.hasSuffix("_v2") || t.hasSuffix("-v2")
            || v2WordRe.firstMatch(in: lbl, range: NSRange(location: 0, length: lns.length)) != nil {
            return 0
        }
        if t.hasPrefix("tik") || t == "vip4k" || t == "vip4ktm"
            || v1WordRe.firstMatch(in: lbl, range: NSRange(location: 0, length: lns.length)) != nil {
            return 2
        }
        return 1
    }

    public static func sortServersByReliability(_ servers: [Hh3dServerOption]) -> [Hh3dServerOption] {
        guard servers.count > 1 else { return servers }
        return servers.enumerated().sorted { a, b in
            let aRank = serverHealthRank(type: a.element.type, label: a.element.label)
            let bRank = serverHealthRank(type: b.element.type, label: b.element.label)
            let aDead = aRank >= 2 ? 1 : 0
            let bDead = bRank >= 2 ? 1 : 0
            if aDead != bDead { return aDead < bDead }
            let aDub = (isVietnameseVoiceoverOrDubbed(a.element.label) || isVietnameseVoiceoverOrDubbed(a.element.type)) ? 0 : 1
            let bDub = (isVietnameseVoiceoverOrDubbed(b.element.label) || isVietnameseVoiceoverOrDubbed(b.element.type)) ? 0 : 1
            if aDub != bDub { return aDub < bDub }
            if aRank != bRank { return aRank < bRank }
            return a.offset < b.offset
        }.map(\.element)
    }

    public static func filterAndSortServers(_ servers: [Hh3dServerOption]) -> [Hh3dServerOption] {
        guard !servers.isEmpty else { return [] }
        let healthy = servers.filter { serverHealthRank(type: $0.type, label: $0.label) < 2 }
        return sortServersByReliability(healthy.isEmpty ? servers : healthy)
    }

    public func buildHalimCompositeServers(
        html: String,
        chapterSt: String,
        pageSvNum: String,
        baseServers: [Hh3dServerOption]
    ) -> [Hh3dServerOption] {
        guard !html.isEmpty, !baseServers.isEmpty, html.lowercased().contains("halim-server") else {
            return baseServers
        }
        // If base buttons already include explicit Vietsub / Thuyết minh labels (e.g. yanhh3d.ee), keep as-is
        for s in baseServers {
            if Self.isVietnameseVoiceoverOrDubbed(s.label) || Self.isVietnameseVoiceoverOrDubbed(s.type) || Self.isVietsubClean(s.label) {
                return baseServers
            }
        }
        let epNorm = chapterSt.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let epNumOnly = epNorm.hasPrefix("tap-") ? String(epNorm.dropFirst(4)) : epNorm
        let blocks = splitByRegex(Self.halimServerSplitRe, html)
        var foundTabs: [(sv: String, label: String, isDub: Bool)] = []
        var seenSv = Set<String>()

        for blk in blocks {
            guard blk.lowercased().contains("halim-server-name") else { continue }
            let secName = cleanText(firstMatch(Self.halimServerNameRe, in: blk))
            guard !secName.isEmpty else { continue }

            var matchedSv = ""
            let bNs = blk as NSString
            for m in Self.anchorRe.matches(in: blk, range: NSRange(location: 0, length: bNs.length)) where m.numberOfRanges >= 4 {
                let attrs = bNs.substring(with: m.range(at: 1))
                let href = unescape(bNs.substring(with: m.range(at: 2))).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                let aEp = firstMatch(Self.anyEpRe, in: attrs).lowercased()
                let aEpNum = aEp.hasPrefix("tap-") ? String(aEp.dropFirst(4)) : aEp
                let epMatch = epNorm.isEmpty
                    || (!aEp.isEmpty && (aEp == epNorm || aEpNum == epNumOnly))
                    || (!epNumOnly.isEmpty && (href.contains("/tap-\(epNumOnly)-") || href.contains("/tap-\(epNumOnly).")))
                if !epMatch { continue }
                var sv = firstMatch(Self.anySvRe, in: attrs)
                if sv.isEmpty { sv = firstMatch(Self.pathSvRe, in: href) }
                if !sv.isEmpty {
                    matchedSv = sv
                    break
                }
            }
            guard !matchedSv.isEmpty, seenSv.insert(matchedSv).inserted else { continue }
            let isDub = Self.isVietnameseVoiceoverOrDubbed(secName)
            foundTabs.append((matchedSv, Self.normalizeSectionAudioDisplay(secName, isDub: isDub), isDub))
        }
        guard foundTabs.count >= 2 else { return baseServers }

        let orderedTabs = foundTabs.filter(\.isDub) + foundTabs.filter { !$0.isDub }
        var composite: [Hh3dServerOption] = []
        for tab in orderedTabs {
            for base in baseServers where !base.type.isEmpty {
                composite.append(Hh3dServerOption(type: "sv\(tab.sv):\(base.type)", label: "\(tab.label) · \(base.label)"))
            }
        }
        return composite.isEmpty ? baseServers : composite
    }

    public func rewriteUrl(siteId: String, rawUrl: String) -> String {
        let trimmed = rawUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !siteId.isEmpty else { return trimmed }
        lock.lock()
        let targetOrigin = _sites.first(where: { $0.id == siteId.lowercased() })?.origin
        lock.unlock()
        guard let targetOrigin, let origU = URL(string: trimmed), let targetU = URL(string: targetOrigin),
              let scheme = targetU.scheme, let host = targetU.host else { return trimmed }
        var comps = URLComponents(url: origU, resolvingAgainstBaseURL: false)
        comps?.scheme = scheme
        comps?.host = host
        comps?.port = targetU.port
        return comps?.string ?? trimmed
    }

    // MARK: - Episodes & Embed Resolution

    public func fetchEpisodes(watchUrl: String) async throws -> WatchFilmDetail {
        let comps = URLComponents(string: watchUrl)
        let siteId = comps?.queryItems?.first(where: { $0.name == "site" })?.value ?? ""
        let rawMovie = comps?.queryItems?.first(where: { $0.name == "movie" })?.value ?? ""
        let movieUrl = rewriteUrl(siteId: siteId, rawUrl: rawMovie)
        guard !movieUrl.isEmpty else { throw URLError(.badURL) }

        if !isForceGatewayEnabled(),
           let direct = try? await fetchEpisodesDirect(siteId: siteId, movieUrl: movieUrl), !direct.episodes.isEmpty {
            return direct
        }
        return try await fetchEpisodesViaGateway(siteId: siteId, movieUrl: movieUrl)
    }

    public func resolveEmbed(rawItemUrl: String, preferredType: String = "") async throws -> Hh3dEmbedResolution {
        if Self.isNguoncEpisodeUrl(rawItemUrl) {
            return try await resolveNguoncEmbed(rawItemUrl: rawItemUrl, preferredType: preferredType)
        }
        let comps = URLComponents(string: rawItemUrl)
        let siteId = comps?.queryItems?.first(where: { $0.name == "site" })?.value ?? ""
        var epUrl = comps?.queryItems?.first(where: { $0.name == "ep" })?.value ?? ""
        if epUrl.isEmpty && Self.isWatchUrl(rawItemUrl) {
            let detail = try await fetchEpisodes(watchUrl: rawItemUrl)
            if let first = detail.episodes.first,
               let lComps = URLComponents(string: first.url),
               let parsedEp = lComps.queryItems?.first(where: { $0.name == "ep" })?.value {
                epUrl = parsedEp
            }
        }
        epUrl = rewriteUrl(siteId: siteId, rawUrl: epUrl)
        guard !epUrl.isEmpty else { throw URLError(.badURL) }

        if !isForceGatewayEnabled(),
           let direct = try? await resolveEmbedDirect(epUrl: epUrl, preferredType: preferredType), !direct.embedUrl.isEmpty {
            return direct
        }
        return try await resolveEmbedViaGateway(siteId: siteId, epUrl: epUrl, preferredType: preferredType)
    }

    private func httpGet(url: String, referer: String? = nil, xhr: Bool = false, proofRetried: Bool = false) async throws -> (String, String) {
        guard let u = URL(string: url) else { throw URLError(.badURL) }
        var req = URLRequest(url: u)
        req.httpMethod = "GET"
        req.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        req.setValue("text/html,application/xhtml+xml,application/json,*/*", forHTTPHeaderField: "Accept")
        req.setValue("vi-VN,vi;q=0.9,en-US;q=0.8", forHTTPHeaderField: "Accept-Language")
        if let referer, !referer.isEmpty { req.setValue(referer, forHTTPHeaderField: "Referer") }
        if xhr { req.setValue("XMLHttpRequest", forHTTPHeaderField: "X-Requested-With") }
        let isBackend = BackendClient.isBackendHost(u.host)
        if isBackend {
            AppProofSigner.shared.sign(request: &req, deviceId: KeychainStore.shared.getOrCreateDeviceId())
        }
        let (data, resp) = try await session.data(for: req)
        if isBackend {
            AppProofSigner.shared.syncFromResponse(resp)
            if let http = resp as? HTTPURLResponse, http.statusCode == 403 && !proofRetried,
               let text = String(data: data, encoding: .utf8), text.contains("proof_clock_skew") {
                if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                   let srv = (obj["serverTime"] as? NSNumber)?.int64Value {
                    AppProofSigner.shared.syncServerTime(srv)
                }
                return try await httpGet(url: url, referer: referer, xhr: xhr, proofRetried: true)
            }
        }
        if let http = resp as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw URLError(.badServerResponse)
        }
        let finalUrl = resp.url?.absoluteString ?? url
        return (finalUrl, String(data: data, encoding: .utf8) ?? "")
    }

    private func fetchEpisodesDirect(siteId: String, movieUrl: String) async throws -> WatchFilmDetail {
        let (finalUrl, html) = try await httpGet(url: movieUrl, referer: movieUrl)
        guard let baseU = URL(string: finalUrl), let scheme = baseU.scheme, let host = baseU.host else {
            throw URLError(.badURL)
        }
        let origin = "\(scheme)://\(host)"
        var title = cleanText(firstMatch(Self.ogTitleRe, in: html))
        if title.isEmpty { title = cleanText(firstMatch(Self.h1Re, in: html)) }
        let poster = firstMatch(Self.ogImageRe, in: html)

        var rawEps: [(num: Double, name: String, url: String, isDub: Bool)] = []

        // 1. Halim multi-tab sites (hoathinh3d, hhkungfu, hhpanda): merge Vietsub + Thuyết Minh cleanly, preferring TM by default
        if html.lowercased().contains("halim-server") {
            let blocks = splitByRegex(Self.halimServerSplitRe, html)
            var byKey: [String: (num: Double, name: String, url: String, isDub: Bool)] = [:]
            var keyOrder: [String] = []
            for blk in blocks where blk.lowercased().contains("halim-server-name") {
                let secName = cleanText(firstMatch(Self.halimServerNameRe, in: blk))
                guard !secName.isEmpty else { continue }
                let isDub = Self.isVietnameseVoiceoverOrDubbed(secName)
                let bNs = blk as NSString
                for m in Self.anchorRe.matches(in: blk, range: NSRange(location: 0, length: bNs.length)) where m.numberOfRanges >= 4 {
                    let href = unescape(bNs.substring(with: m.range(at: 2))).trimmingCharacters(in: .whitespacesAndNewlines)
                    let inner = bNs.substring(with: m.range(at: 3))
                    guard let parsed = parseEpisodeAnchor(origin: origin, href: href, inner: inner, appendSvTag: false) else { continue }
                    let key = episodeMergeKey(num: parsed.num, lowerPath: parsed.lowPath, label: parsed.label)
                    if let existing = byKey[key] {
                        if isDub && !existing.isDub {
                            byKey[key] = (parsed.num, parsed.label, parsed.fullUrl, true)
                        }
                    } else {
                        byKey[key] = (parsed.num, parsed.label, parsed.fullUrl, isDub)
                        keyOrder.append(key)
                    }
                }
            }
            rawEps = keyOrder.compactMap { byKey[$0] }
        }

        // 2. Standard single-list / yanhh3d fallback
        if rawEps.isEmpty {
            let ns = html as NSString
            var seen = Set<String>()
            for m in Self.anchorRe.matches(in: html, range: NSRange(location: 0, length: ns.length)) where m.numberOfRanges >= 4 {
                let href = unescape(ns.substring(with: m.range(at: 2))).trimmingCharacters(in: .whitespacesAndNewlines)
                let inner = ns.substring(with: m.range(at: 3))
                guard let parsed = parseEpisodeAnchor(origin: origin, href: href, inner: inner, appendSvTag: true),
                      seen.insert(parsed.fullUrl).inserted else { continue }
                rawEps.append((parsed.num, parsed.label, parsed.fullUrl, Self.isVietnameseVoiceoverOrDubbed(parsed.label)))
            }
        }

        // Strictly ascending numeric order (Tập 1, Tập 2, Tập 3...)
        let indexed = rawEps.enumerated().map { ($0.offset, $0.element) }.sorted { a, b in
            let aHas = a.1.num >= 0, bHas = b.1.num >= 0
            if aHas && bHas {
                if a.1.num != b.1.num { return a.1.num < b.1.num }
                if a.1.isDub != b.1.isDub { return a.1.isDub }
            } else if aHas != bHas {
                return aHas
            }
            return a.0 < b.0
        }

        let items = indexed.map { (_, ep) -> EpisodeItem in
            EpisodeItem(name: ep.name, server: "3D Embed", url: buildLocalEpUrl(siteId: siteId, epUrl: ep.url))
        }
        return WatchFilmDetail(title: SubtitleSanitizer.cleanMovieTitle(title), poster: poster, episodes: items, firstUrl: items.first?.url ?? "")
    }

    private func parseEpisodeAnchor(
        origin: String,
        href: String,
        inner: String,
        appendSvTag: Bool
    ) -> (num: Double, label: String, fullUrl: String, lowPath: String)? {
        let full = resolveRelative(origin: origin, href: href).components(separatedBy: "#").first ?? ""
        guard let fullU = URL(string: full), full.hasPrefix("http") else { return nil }
        let lowPath = fullU.path.lowercased()
        let isEp = lowPath.contains("/tap-")
            || (lowPath.contains("/xem-phim-") && lowPath.hasSuffix(".html"))
            || (lowPath.contains("/watch-") && lowPath.hasSuffix(".html"))
        guard isEp else { return nil }

        var label = cleanText(inner)
        let lowLabel = label.lowercased()
        if label.isEmpty || label.count > 60 || lowLabel.contains("xem phim") || lowLabel.contains("xem ngay") {
            let slug = firstMatch(Self.pathEpSlugRe, in: lowPath)
            guard !slug.isEmpty else { return nil }
            label = "Tập " + slug.replacingOccurrences(of: "tap-", with: "", options: .caseInsensitive)
        }
        let lns = label as NSString
        if Self.pureNumRe.firstMatch(in: label, range: NSRange(location: 0, length: lns.length)) != nil {
            label = "Tập \(label)"
        }
        if appendSvTag {
            let svTag = firstMatch(Self.pathSvRe, in: lowPath)
            if !svTag.isEmpty && svTag != "1" && !label.lowercased().contains("sv") && !label.lowercased().contains("tm") {
                label += " (SV\(svTag))"
            }
        }
        let numStr = firstMatch(Self.epNumRe, in: label)
        let num = Double(numStr) ?? -1.0
        return (num, label, full, lowPath)
    }

    private func episodeMergeKey(num: Double, lowerPath: String, label: String) -> String {
        if num >= 0 {
            if abs(num - num.rounded()) < 0.0001 { return "n:\(Int64(num.rounded()))" }
            return "n:\(num)"
        }
        let slug = firstMatch(Self.pathEpSlugRe, in: lowerPath)
        if !slug.isEmpty { return "s:\(slug.lowercased())" }
        return "l:\(SubtitleSanitizer.foldAsciiLower(label))"
    }

    private func fetchEpisodesViaGateway(siteId: String, movieUrl: String) async throws -> WatchFilmDetail {
        guard let urlStr = buildFallbackUrl(mode: "episodes", siteId: siteId, targetUrl: movieUrl) else {
            throw URLError(.badURL)
        }
        let (_, body) = try await httpGet(url: urlStr)
        guard let data = body.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let arr = obj["episodes"] as? [[String: Any]] else {
            throw URLError(.cannotParseResponse)
        }
        let items = arr.compactMap { row -> EpisodeItem? in
            guard let u = row["url"] as? String, !u.isEmpty else { return nil }
            let n = (row["name"] as? String) ?? "Tập"
            return EpisodeItem(name: n, server: "3D Embed", url: buildLocalEpUrl(siteId: siteId, epUrl: u))
        }
        let sorted = EpisodeOrder.sort(items)
        return WatchFilmDetail(
            title: SubtitleSanitizer.cleanMovieTitle((obj["title"] as? String) ?? ""),
            poster: (obj["poster"] as? String) ?? "",
            episodes: sorted,
            firstUrl: sorted.first?.url ?? ""
        )
    }

    private func resolveEmbedDirect(epUrl: String, preferredType: String) async throws -> Hh3dEmbedResolution {
        let (finalUrl, html) = try await httpGet(url: epUrl, referer: epUrl)
        guard let u = URL(string: finalUrl), let scheme = u.scheme, let host = u.host else {
            throw URLError(.badURL)
        }
        let origin = "\(scheme)://\(host)"
        let path = u.path

        var servers: [Hh3dServerOption] = []
        var seenTypes = Set<String>()
        let hNs = html as NSString
        for m in Self.serverBtnRe.matches(in: html, range: NSRange(location: 0, length: hNs.length)) where m.numberOfRanges >= 4 {
            let svType = unescape(hNs.substring(with: m.range(at: 2))).trimmingCharacters(in: .whitespacesAndNewlines)
            let svLabel = cleanText(hNs.substring(with: m.range(at: 3)))
            guard !svType.isEmpty, seenTypes.insert(svType).inserted else { continue }
            servers.append(Hh3dServerOption(type: svType, label: svLabel.isEmpty ? svType : svLabel))
        }

        var postId = firstMatch(Self.activePidRe, in: html)
        if postId.isEmpty { postId = firstMatch(Self.movieInfoIdRe, in: html) }
        if postId.isEmpty { postId = firstMatch(Self.anyPidRe, in: html) }

        let urlSlug = firstMatch(Self.pathEpSlugRe, in: path)
        var chapterSt = firstMatch(Self.activeEpRe, in: html)
        if chapterSt.isEmpty && !urlSlug.isEmpty {
            let numOnly = urlSlug.replacingOccurrences(of: "tap-", with: "", options: .caseInsensitive)
            if html.contains("data-ep=\"\(urlSlug)\"") { chapterSt = urlSlug }
            else if html.contains("data-ep=\"\(numOnly)\"") { chapterSt = numOnly }
            else { chapterSt = urlSlug }
        }
        if chapterSt.isEmpty { chapterSt = firstMatch(Self.anyEpRe, in: html) }

        var svNum = firstMatch(Self.pathSvRe, in: path)
        if svNum.isEmpty { svNum = firstMatch(Self.anySvRe, in: html) }
        if svNum.isEmpty { svNum = "1" }

        let rawPhp = firstMatch(Self.playerPhpRe, in: html)
        let playerPhp = rawPhp.isEmpty ? "\(origin)/player/player.php" : resolveRelative(origin: origin, href: rawPhp)

        servers = buildHalimCompositeServers(html: html, chapterSt: chapterSt, pageSvNum: svNum, baseServers: servers)
        servers = Self.filterAndSortServers(servers)
        var chosen = Self.pickPreferredServerType(servers, requested: preferredType)
        if chosen.isEmpty { chosen = "pro" }

        var embedUrl = ""
        var blockedFallbackEmbed = ""
        var blockedFallbackType = ""
        if html.contains("dox_ajax_player"), !postId.isEmpty, !chapterSt.isEmpty {
            var tryTypes: [String] = [chosen]
            for s in servers where !tryTypes.contains(s.type) {
                tryTypes.append(s.type)
            }
            for candType in tryTypes.prefix(6) {
                var ajaxSv = svNum
                var ajaxType = candType
                let cNs = candType as NSString
                if let cm = Self.compositeSvTypeRe.firstMatch(in: candType, range: NSRange(location: 0, length: cNs.length)), cm.numberOfRanges >= 3 {
                    ajaxSv = cNs.substring(with: cm.range(at: 1))
                    ajaxType = cNs.substring(with: cm.range(at: 2))
                }
                if var aComps = URLComponents(string: playerPhp) {
                    aComps.queryItems = [
                        URLQueryItem(name: "action", value: "dox_ajax_player"),
                        URLQueryItem(name: "post_id", value: postId),
                        URLQueryItem(name: "chapter_st", value: chapterSt),
                        URLQueryItem(name: "type", value: ajaxType),
                        URLQueryItem(name: "sv", value: ajaxSv)
                    ]
                    if let ajaxUrl = aComps.string,
                       let (_, ahtml) = try? await httpGet(url: ajaxUrl, referer: finalUrl, xhr: true) {
                        let cand = normalizeEmbed(firstMatch(Self.iframeSrcRe, in: ahtml))
                        if !cand.isEmpty {
                            if Self.isBlockedEmbedUrl(cand) {
                                if blockedFallbackEmbed.isEmpty {
                                    blockedFallbackEmbed = cand
                                    blockedFallbackType = candType
                                }
                                continue
                            }
                            embedUrl = cand
                            chosen = candType
                            break
                        }
                    }
                }
            }
            if embedUrl.isEmpty && !blockedFallbackEmbed.isEmpty {
                embedUrl = blockedFallbackEmbed
                chosen = blockedFallbackType
            }
        }
        if embedUrl.isEmpty {
            let ns = html as NSString
            for m in Self.iframeSrcRe.matches(in: html, range: NSRange(location: 0, length: ns.length)) where m.numberOfRanges >= 2 {
                let cand = normalizeEmbed(unescape(ns.substring(with: m.range(at: 1))))
                let lo = cand.lowercased()
                if !cand.isEmpty && !lo.contains("google") && !lo.contains("facebook") {
                    embedUrl = cand
                    break
                }
            }
        }

        let directHls = embedUrl.lowercased().contains(".m3u8") ? embedUrl : ""
        return Hh3dEmbedResolution(
            epUrl: finalUrl,
            embedUrl: embedUrl,
            directHlsUrl: directHls,
            pageMode: embedUrl.isEmpty,
            selectedType: chosen,
            servers: servers,
            viaFallback: false
        )
    }

    private func resolveEmbedViaGateway(siteId: String, epUrl: String, preferredType: String) async throws -> Hh3dEmbedResolution {
        let reqClean = preferredType.trimmingCharacters(in: .whitespacesAndNewlines)
        let first = try await fetchEmbedFromGatewayOnce(siteId: siteId, epUrl: epUrl, preferredType: reqClean)
        if !first.servers.isEmpty {
            let selInHealthy = first.servers.contains { $0.type.caseInsensitiveCompare(first.selectedType) == .orderedSame }
            let selIsDead = Self.serverHealthRank(type: first.selectedType, label: "") >= 2 || Self.isBlockedEmbedUrl(first.embedUrl)
            if reqClean.isEmpty || !selInHealthy || selIsDead {
                let bestType = Self.pickPreferredServerType(first.servers, requested: reqClean)
                if !bestType.isEmpty && (bestType.caseInsensitiveCompare(first.selectedType) != .orderedSame || selIsDead) {
                    if let better = try? await fetchEmbedFromGatewayOnce(siteId: siteId, epUrl: epUrl, preferredType: bestType),
                       !better.embedUrl.isEmpty {
                        return better
                    }
                }
            }
        }
        return first
    }

    private func fetchEmbedFromGatewayOnce(siteId: String, epUrl: String, preferredType: String) async throws -> Hh3dEmbedResolution {
        var cleanType = preferredType.trimmingCharacters(in: .whitespacesAndNewlines)
        let cNs = cleanType as NSString
        if let cm = Self.compositeSvTypeRe.firstMatch(in: cleanType, range: NSRange(location: 0, length: cNs.length)), cm.numberOfRanges >= 3 {
            cleanType = cNs.substring(with: cm.range(at: 2))
        }
        guard let urlStr = buildFallbackUrl(mode: "resolve", siteId: siteId, targetUrl: epUrl, serverType: cleanType) else {
            throw URLError(.badURL)
        }
        let (_, body) = try await httpGet(url: urlStr)
        guard let data = body.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw URLError(.cannotParseResponse)
        }
        let sArr = (obj["servers"] as? [[String: Any]]) ?? []
        let servers = Self.filterAndSortServers(sArr.compactMap { s -> Hh3dServerOption? in
            guard let t = s["type"] as? String, !t.isEmpty else { return nil }
            return Hh3dServerOption(type: t, label: (s["label"] as? String) ?? t)
        })
        let emb = normalizeEmbed((obj["embedUrl"] as? String) ?? "")
        let directHls = emb.lowercased().contains(".m3u8") ? emb : ((obj["m3u8"] as? String) ?? "")
        let rawSelected = (obj["selectedType"] as? String) ?? cleanType
        let validSelected = servers.first(where: { $0.type.caseInsensitiveCompare(rawSelected) == .orderedSame })?.type
            ?? Self.pickPreferredServerType(servers, requested: cleanType)
        return Hh3dEmbedResolution(
            epUrl: (obj["epUrl"] as? String) ?? epUrl,
            embedUrl: emb,
            directHlsUrl: directHls,
            pageMode: emb.isEmpty || ((obj["pageMode"] as? Bool) ?? false),
            selectedType: validSelected,
            servers: servers,
            viaFallback: true
        )
    }

    // MARK: - Dedicated HH 3D Search across Dynamic Admin Sites

    public func searchHh3dMovies(query: String, siteFilter: String = "all") async -> (hits: [Hh3dSearchHit], failedSites: [String]) {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return ([], []) }
        let allSites = configuredSites()
        let filter = siteFilter.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let targets = allSites.filter { filter.isEmpty || filter == "all" || $0.id == filter }
        guard !targets.isEmpty else { return ([], []) }

        let encQ = q.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? q
        var perSite = Array(repeating: (hits: [Hh3dSearchHit](), ok: false, name: ""), count: targets.count)

        await withTaskGroup(of: (Int, [Hh3dSearchHit], Bool, String).self) { group in
            for (idx, site) in targets.enumerated() {
                group.addTask {
                    let searchUrl = "\(site.origin)/?s=\(encQ)"
                    do {
                        let (_, html) = try await self.httpGet(url: searchUrl, referer: "\(site.origin)/")
                        let hits = self.parseSearchHtml(siteId: site.id, siteName: site.name, origin: site.origin, html: html)
                        return (idx, hits, true, site.name)
                    } catch {
                        return (idx, [], false, site.name)
                    }
                }
            }
            for await (idx, hits, ok, name) in group {
                perSite[idx] = (hits, ok, name)
            }
        }

        var merged: [Hh3dSearchHit] = []
        var seenKeys = Set<String>()
        var failed: [String] = []
        var maxLen = 0
        for entry in perSite {
            if entry.hits.count > maxLen { maxLen = entry.hits.count }
            if !entry.ok { failed.append(entry.name) }
        }
        // Round-robin interleave across configured 3D sites
        for r in 0..<maxLen {
            for entry in perSite where r < entry.hits.count {
                let hit = entry.hits[r]
                let key = "\(hit.siteId)|\(hit.movieUrl.lowercased())"
                if seenKeys.insert(key).inserted {
                    merged.append(hit)
                }
            }
        }
        return (merged, failed)
    }

    private func parseSearchHtml(siteId: String, siteName: String, origin: String, html: String) -> [Hh3dSearchHit] {
        guard !html.isEmpty else { return [] }
        let body: String
        if let r = html.range(of: "<body", options: .caseInsensitive) {
            body = String(html[r.lowerBound...])
        } else {
            body = html
        }

        var out: [Hh3dSearchHit] = []
        var seen = Set<String>()
        let bNs = body as NSString

        // 1. Halim theme cards (hoathinh3d, hhkungfu, hhpanda)
        for m in Self.articleBlockRe.matches(in: body, range: NSRange(location: 0, length: bNs.length)) {
            let block = bNs.substring(with: m.range)
            let blkNs = block as NSString
            guard let lm = Self.halimThumbRe.firstMatch(in: block, range: NSRange(location: 0, length: blkNs.length)) else { continue }
            let anchorTag = blkNs.substring(with: lm.range)
            let href = firstMatch(Self.hrefAttrRe, in: anchorTag)
            guard !href.isEmpty else { continue }
            appendParsedSearchBlock(siteId: siteId, siteName: siteName, origin: origin, rawHref: href, anchorTag: anchorTag, block: block, seen: &seen, out: &out)
        }

        // 2. Flw-item theme cards (yanhh3d)
        if out.isEmpty && body.contains("flw-item") {
            for part in splitByRegex(Self.flwItemSplitRe, body) where part.contains("flw-item") {
                let block = part.count > 2600 ? String(part.prefix(2600)) : part
                let blkNs = block as NSString
                guard let lm = Self.flwLinkRe.firstMatch(in: block, range: NSRange(location: 0, length: blkNs.length)) else { continue }
                let anchorTag = blkNs.substring(with: lm.range)
                let href = firstMatch(Self.hrefAttrRe, in: anchorTag)
                guard !href.isEmpty else { continue }
                appendParsedSearchBlock(siteId: siteId, siteName: siteName, origin: origin, rawHref: href, anchorTag: anchorTag, block: block, seen: &seen, out: &out)
            }
        }
        return out
    }

    private func appendParsedSearchBlock(
        siteId: String,
        siteName: String,
        origin: String,
        rawHref: String,
        anchorTag: String,
        block: String,
        seen: inout Set<String>,
        out: inout [Hh3dSearchHit]
    ) {
        var fullUrl = resolveRelative(origin: origin, href: unescape(rawHref).trimmingCharacters(in: .whitespacesAndNewlines))
        if let hash = fullUrl.firstIndex(of: "#") { fullUrl = String(fullUrl[..<hash]) }
        while fullUrl.hasSuffix("/") && fullUrl.count > origin.count + 1 {
            fullUrl.removeLast()
        }
        guard fullUrl.hasPrefix("http"), let u = URL(string: fullUrl) else { return }
        let lowPath = u.path.lowercased()
        if lowPath.isEmpty || lowPath == "/"
            || lowPath.contains("/the-loai/") || lowPath.contains("/tag/")
            || lowPath.contains("/category/") || lowPath.contains("/page/")
            || lowPath.contains("/author/") || lowPath.contains("/tap-") {
            return
        }
        guard seen.insert(fullUrl.lowercased()).inserted else { return }

        var title = cleanText(firstMatch(Self.titleAttrRe, in: anchorTag))
        if title.isEmpty { title = cleanText(firstMatch(Self.h2h3TitleRe, in: block)) }
        guard !title.isEmpty else { return }

        var poster = resolveRelative(origin: origin, href: firstMatch(Self.imgDataSrcRe, in: block))
        if poster.isEmpty || poster.lowercased().hasPrefix("data:") {
            let cand = resolveRelative(origin: origin, href: firstMatch(Self.imgSrcRe, in: block))
            if !cand.lowercased().hasPrefix("data:") { poster = cand }
        }
        let badge = cleanText(firstMatch(Self.statusBadgeRe, in: block))
        let watchUrl = buildWatchUrl(siteId: siteId, movieUrl: fullUrl)
        out.append(Hh3dSearchHit(
            id: "\(siteId)-\(fullUrl.hashValue)",
            siteId: siteId,
            siteName: siteName,
            title: title,
            movieUrl: fullUrl,
            watchUrl: watchUrl,
            poster: poster,
            badge: badge
        ))
    }

    // MARK: - NguonC (Rap 8) Resolver with Movie-Keyed LRU Cache & Direct m3u8 Extraction

    public func fetchNguoncEpisodes(watchUrl: String) async throws -> WatchFilmDetail {
        let comps = URLComponents(string: watchUrl)
        let slug = (comps?.queryItems?.first(where: { $0.name == "slug" })?.value ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        guard !slug.isEmpty else { throw URLError(.badURL) }

        let origin = currentNguoncOrigin()
        let enc = slug.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? slug
        let apiUrl = "\(origin)/api/film/\(enc)"
        var body = ""
        if let (_, directBody) = try? await httpGet(url: apiUrl, referer: "\(origin)/"), !directBody.isEmpty {
            body = directBody
        } else if let fbUrl = buildNguoncFallbackUrl(mode: "episodes", paramValue: slug) {
            (_, body) = try await httpGet(url: fbUrl)
        } else {
            throw URLError(.cannotLoadFromNetwork)
        }
        guard let data = body.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw URLError(.cannotParseResponse)
        }
        let movie = root["movie"] as? [String: Any]
        let title = SubtitleSanitizer.cleanMovieTitle(cleanText((movie?["name"] as? String) ?? (root["title"] as? String) ?? slug))
        let poster = (movie?["thumb_url"] as? String) ?? (movie?["poster_url"] as? String) ?? (root["poster"] as? String) ?? ""
        let rawServers = (movie?["episodes"] as? [[String: Any]]) ?? (root["servers"] as? [[String: Any]]) ?? []

        var epByKey: [String: (num: Double, item: EpisodeItem)] = [:]
        var epOrder: [String] = []
        var serversByKey: [String: [Hh3dServerOption]] = [:]

        for (si, sv) in rawServers.enumerated() {
            let svName = cleanText((sv["server_name"] as? String) ?? "Server #\(si + 1)")
            let items = (sv["items"] as? [[String: Any]]) ?? []
            for (ei, it) in items.enumerated() {
                let epName = cleanText((it["name"] as? String) ?? "Tập \(ei + 1)")
                let epSlug = ((it["slug"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                let embed = ((it["embed"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let m3u8 = ((it["m3u8"] as? String) ?? (it["link_m3u8"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let hasEmbed = embed.hasPrefix("https://") || embed.hasPrefix("http://")
                let hasM3u8 = m3u8.hasPrefix("https://") || m3u8.hasPrefix("http://")
                guard hasEmbed || hasM3u8 else { continue }

                let epKey = epSlug.isEmpty ? "ep-\(ei + 1)" : epSlug
                let targetForToken = hasEmbed ? embed : m3u8
                let embToken = "emb:\(svName)|\(targetForToken)"
                var list = serversByKey[epKey] ?? []
                if !list.contains(where: { $0.type == embToken }) {
                    list.append(Hh3dServerOption(type: embToken, label: svName, directHlsUrl: hasM3u8 ? m3u8 : ""))
                    serversByKey[epKey] = list
                }
                if epByKey[epKey] == nil {
                    let eNs = epName as NSString
                    let display = Self.pureNumRe.firstMatch(in: epName, range: NSRange(location: 0, length: eNs.length)) != nil ? "Tập \(epName)" : epName
                    let numStr = firstMatch(Self.epNumRe, in: epName)
                    let num = epName.uppercased() == "FULL" ? 1.0 : (Double(numStr) ?? Double(ei + 1))
                    var epComps = URLComponents(string: "https://nguonc.luxubu.local/ep")
                    epComps?.queryItems = [
                        URLQueryItem(name: "slug", value: slug),
                        URLQueryItem(name: "ep", value: epKey)
                    ]
                    let localUrl = epComps?.string ?? "https://nguonc.luxubu.local/ep?slug=\(enc)&ep=\(epKey)"
                    epByKey[epKey] = (num, EpisodeItem(name: display, server: "", url: localUrl))
                    epOrder.append(epKey)
                }
            }
        }

        // Movie-keyed LRU cache (max 32 movies, unlimited episodes per movie)
        lock.lock()
        _nguoncMovieServers[slug] = serversByKey
        if let idx = _nguoncMovieOrder.firstIndex(of: slug) {
            _nguoncMovieOrder.remove(at: idx)
        }
        _nguoncMovieOrder.append(slug)
        while _nguoncMovieOrder.count > 32 {
            let evicted = _nguoncMovieOrder.removeFirst()
            _nguoncMovieServers.removeValue(forKey: evicted)
        }
        lock.unlock()

        let sorted = epOrder.compactMap { epByKey[$0] }.sorted { a, b in
            if a.num != b.num { return a.num < b.num }
            return a.item.name.localizedCaseInsensitiveCompare(b.item.name) == .orderedAscending
        }.map(\.item)
        return WatchFilmDetail(title: title, poster: poster, episodes: sorted, firstUrl: sorted.first?.url ?? "")
    }

    public func resolveNguoncEmbed(rawItemUrl: String, preferredType: String = "") async throws -> Hh3dEmbedResolution {
        let comps = URLComponents(string: rawItemUrl)
        let slug = (comps?.queryItems?.first(where: { $0.name == "slug" })?.value ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        var epKey = (comps?.queryItems?.first(where: { $0.name == "ep" })?.value ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        guard !slug.isEmpty else { throw URLError(.badURL) }

        lock.lock()
        var svList = _nguoncMovieServers[slug]?[epKey] ?? []
        lock.unlock()
        if svList.isEmpty {
            let enc = slug.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? slug
            let detail = try await fetchNguoncEpisodes(watchUrl: "https://nguonc.luxubu.local/watch?slug=\(enc)")
            if epKey.isEmpty, let first = detail.episodes.first,
               let fc = URLComponents(string: first.url),
               let parsedEp = fc.queryItems?.first(where: { $0.name == "ep" })?.value?.lowercased() {
                epKey = parsedEp
            }
            lock.lock()
            svList = _nguoncMovieServers[slug]?[epKey] ?? []
            lock.unlock()
        }
        guard !svList.isEmpty else { throw URLError(.resourceUnavailable) }
        svList = Self.filterAndSortServers(svList)

        let chosen = Self.pickPreferredServerType(svList, requested: preferredType)
        let chosenOpt = svList.first(where: { $0.type == chosen }) ?? svList[0]
        var embedUrl = ""
        if chosenOpt.type.hasPrefix("emb:"), let bar = chosenOpt.type.firstIndex(of: "|") {
            embedUrl = String(chosenOpt.type[chosenOpt.type.index(after: bar)...]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        var directHls = chosenOpt.directHlsUrl
        if directHls.isEmpty && embedUrl.lowercased().contains(".m3u8") {
            directHls = embedUrl
        }
        // On tvOS if the selected server has no direct m3u8, prefer any sibling server that provides direct m3u8
        if directHls.isEmpty, let anyHls = svList.first(where: { !$0.directHlsUrl.isEmpty }) {
            directHls = anyHls.directHlsUrl
        }
        let origin = currentNguoncOrigin()
        return Hh3dEmbedResolution(
            epUrl: "\(origin)/phim/\(slug)",
            embedUrl: embedUrl,
            directHlsUrl: directHls,
            pageMode: embedUrl.isEmpty,
            selectedType: chosenOpt.type,
            servers: svList,
            viaFallback: false
        )
    }

    public func searchNguoncMovies(query: String) async throws -> [NguoncSearchHit] {
        let clean = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return [] }
        let origin = currentNguoncOrigin()
        let enc = clean.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? clean
        let apiUrl = "\(origin)/api/films/search?keyword=\(enc)"
        var body = ""
        if let (_, directBody) = try? await httpGet(url: apiUrl, referer: "\(origin)/"), !directBody.isEmpty {
            body = directBody
        } else if let fbUrl = buildNguoncFallbackUrl(mode: "search", paramValue: clean) {
            (_, body) = try await httpGet(url: fbUrl)
        }
        guard let data = body.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let arr = root["items"] as? [[String: Any]] else {
            return []
        }
        var out: [NguoncSearchHit] = []
        var seen = Set<String>()
        for it in arr {
            let slug = ((it["slug"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let title = cleanText((it["name"] as? String) ?? "")
            guard !slug.isEmpty, !title.isEmpty, seen.insert(slug).inserted else { continue }
            let poster = ((it["thumb_url"] as? String) ?? (it["poster_url"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let parts = [
                cleanText((it["current_episode"] as? String) ?? ""),
                cleanText((it["quality"] as? String) ?? ""),
                cleanText((it["language"] as? String) ?? "")
            ].filter { !$0.isEmpty }
            out.append(NguoncSearchHit(slug: slug, title: title, poster: poster, badge: parts.joined(separator: " · ")))
        }
        return out
    }

    // MARK: - Low-Level Helpers

    private func buildWatchUrl(siteId: String, movieUrl: String) -> String {
        var comps = URLComponents(string: "https://hh3d.luxubu.local/watch")
        comps?.queryItems = [
            URLQueryItem(name: "site", value: siteId),
            URLQueryItem(name: "movie", value: movieUrl)
        ]
        return comps?.string ?? movieUrl
    }

    private func buildLocalEpUrl(siteId: String, epUrl: String) -> String {
        var comps = URLComponents(string: "https://hh3d.luxubu.local/ep")
        comps?.queryItems = [
            URLQueryItem(name: "site", value: siteId),
            URLQueryItem(name: "ep", value: epUrl)
        ]
        return comps?.string ?? epUrl
    }

    private func firstMatch(_ re: NSRegularExpression, in text: String) -> String {
        let ns = text as NSString
        guard let m = re.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)), m.numberOfRanges > 1 else { return "" }
        return unescape(ns.substring(with: m.range(at: 1))).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func splitByRegex(_ re: NSRegularExpression, _ text: String) -> [String] {
        let ns = text as NSString
        let matches = re.matches(in: text, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return [text] }
        var out: [String] = []
        var cursor = 0
        for m in matches {
            let loc = m.range.location
            if loc >= cursor {
                out.append(ns.substring(with: NSRange(location: cursor, length: loc - cursor)))
            }
            cursor = loc + m.range.length
        }
        if cursor <= ns.length {
            out.append(ns.substring(from: cursor))
        }
        return out
    }

    private func normalizeEmbed(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("//") { s = "https:" + s }
        guard s.hasPrefix("https://") || s.hasPrefix("http://") else { return "" }
        let pathOnly = (s.components(separatedBy: CharacterSet(charactersIn: "?#")).first ?? s).lowercased()
        if pathOnly.contains("/not-found") || pathOnly.hasSuffix(".jpg") || pathOnly.hasSuffix(".jpeg")
            || pathOnly.hasSuffix(".png") || pathOnly.hasSuffix(".webp") || pathOnly.hasSuffix(".gif")
            || pathOnly.hasSuffix(".svg") || pathOnly.hasSuffix(".ico") {
            return ""
        }
        return s
    }

    private func resolveRelative(origin: String, href: String) -> String {
        if href.hasPrefix("http://") || href.hasPrefix("https://") { return href }
        if href.hasPrefix("//") { return "https:" + href }
        if href.hasPrefix("/") { return origin + href }
        return origin + "/" + href
    }

    private func cleanText(_ raw: String) -> String {
        let ns1 = raw as NSString
        let stripped = Self.tagRe.stringByReplacingMatches(in: raw, range: NSRange(location: 0, length: ns1.length), withTemplate: " ")
        let unescaped = unescape(stripped)
        let ns2 = unescaped as NSString
        return Self.whitespaceRe.stringByReplacingMatches(in: unescaped, range: NSRange(location: 0, length: ns2.length), withTemplate: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func unescape(_ s: String) -> String {
        s.replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#039;", with: "'")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&nbsp;", with: " ")
    }

    // MARK: - Task 1: Direct-HLS Cross-Resolver Fallback (phimapi.com / ophim1.com) for Apple TV tvOS

    private static let crossEpNumRe = try! NSRegularExpression(pattern: #"(?:tập|tap|ep|episode)?\s*0*(\d+(?:\.\d+)?)"#, options: [.caseInsensitive])
    private static let crossUrlEpRe = try! NSRegularExpression(pattern: #"(?:tap|ep|episode)[\-_]?0*(\d+)"#, options: [.caseInsensitive])

    private static func normalizeCrossTitle(_ raw: String) -> String {
        let clean = SubtitleSanitizer.extractFallbackSearchQuery(raw)
        return clean
            .replacingOccurrences(of: "đ", with: "d")
            .replacingOccurrences(of: "Đ", with: "d")
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
            .lowercased()
            .replacingOccurrences(of: #"[^a-z0-9\s]+"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func extractEpisodeNumber(epName: String?, rawUrl: String) -> Double? {
        if let name = epName, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let cleaned = name.replacingOccurrences(of: #"\[[^\]]*\]"#, with: "", options: .regularExpression)
            let ns = cleaned as NSString
            if let m = crossEpNumRe.firstMatch(in: cleaned, range: NSRange(location: 0, length: ns.length)), m.numberOfRanges > 1 {
                if let val = Double(ns.substring(with: m.range(at: 1))) { return val }
            }
        }
        let nsUrl = rawUrl as NSString
        if let m = crossUrlEpRe.firstMatch(in: rawUrl, range: NSRange(location: 0, length: nsUrl.length)), m.numberOfRanges > 1 {
            if let val = Double(nsUrl.substring(with: m.range(at: 1))) { return val }
        }
        return nil
    }

    /// Resolves a direct playable `.m3u8` URL from KKPhim (`phimapi.com`) or OPhim (`ophim1.com`)
    /// when an HH 3D or Cinema 8 (NguonC) episode only provides a browser-only JS embed on Apple TV.
    public func resolveDirectHlsCrossFallback(
        title: String,
        epName: String?,
        rawItemUrl: String,
        preferDub: Bool = false
    ) async -> String? {
        let query = SubtitleSanitizer.extractFallbackSearchQuery(title)
        let normTarget = Self.normalizeCrossTitle(query)
        guard normTarget.count >= 2 else { return nil }
        let wantedEp = Self.extractEpisodeNumber(epName: epName, rawUrl: rawItemUrl)

        let encodedQ = query.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? query
        let kkOrig = currentCinemaOrigin("kk", fallback: "https://phimapi.com")
        let searchEndpoints = [
            ("\(kkOrig)/v1/api/tim-kiem?keyword=\(encodedQ)&limit=6", "\(kkOrig)/phim/"),
            ("https://ophim1.com/v1/api/tim-kiem?keyword=\(encodedQ)&limit=6", "https://ophim1.com/phim/")
        ]

        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 6
        cfg.timeoutIntervalForResource = 10
        let crossSession = URLSession(configuration: cfg)

        for (searchUrlStr, detailPrefix) in searchEndpoints {
            guard let searchUrl = URL(string: searchUrlStr),
                  let (sData, sResp) = try? await crossSession.data(from: searchUrl),
                  let sHttp = sResp as? HTTPURLResponse, sHttp.statusCode == 200,
                  let root = try? JSONSerialization.jsonObject(with: sData) as? [String: Any],
                  let dataObj = root["data"] as? [String: Any],
                  let items = dataObj["items"] as? [[String: Any]], !items.isEmpty else {
                continue
            }

            // Pick best title match
            var bestSlug: String? = nil
            var bestScore = 0
            for it in items {
                guard let slug = it["slug"] as? String, !slug.isEmpty else { continue }
                let n1 = Self.normalizeCrossTitle(it["name"] as? String ?? "")
                let n2 = Self.normalizeCrossTitle(it["origin_name"] as? String ?? "")
                var score = 0
                if n1 == normTarget || n2 == normTarget { score = 100 }
                else if n1.contains(normTarget) || normTarget.contains(n1) { score = 85 }
                else if !n2.isEmpty && (n2.contains(normTarget) || normTarget.contains(n2)) { score = 80 }
                if score > bestScore {
                    bestScore = score
                    bestSlug = slug
                }
            }
            guard bestScore >= 75, let slug = bestSlug,
                  let detailUrl = URL(string: detailPrefix + slug),
                  let (dData, dResp) = try? await crossSession.data(from: detailUrl),
                  let dHttp = dResp as? HTTPURLResponse, dHttp.statusCode == 200,
                  let dRoot = try? JSONSerialization.jsonObject(with: dData) as? [String: Any],
                  let servers = dRoot["episodes"] as? [[String: Any]] else {
                continue
            }

            var dubCandidates: [String] = []
            var subCandidates: [String] = []
            for srv in servers {
                let sName = (srv["server_name"] as? String ?? "").lowercased()
                let isDub = sName.contains("thuyết minh") || sName.contains("thuyet minh") || sName.contains("lồng tiếng") || sName.contains("long tieng")
                guard let epList = srv["server_data"] as? [[String: Any]] else { continue }
                var matchedUrl: String? = nil
                if let wanted = wantedEp {
                    for ep in epList {
                        let eName = ep["name"] as? String ?? ""
                        let eSlug = ep["slug"] as? String ?? ""
                        let m3u8 = (ep["link_m3u8"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                        guard m3u8.hasPrefix("http") else { continue }
                        if let eNum = Self.extractEpisodeNumber(epName: eName, rawUrl: eSlug), abs(eNum - wanted) < 0.01 {
                            matchedUrl = m3u8
                            break
                        }
                    }
                } else {
                    for ep in epList {
                        let m3u8 = (ep["link_m3u8"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                        if m3u8.hasPrefix("http") { matchedUrl = m3u8; break }
                    }
                }
                if let m = matchedUrl {
                    if isDub { dubCandidates.append(m) } else { subCandidates.append(m) }
                }
            }
            let ordered = preferDub ? (dubCandidates + subCandidates) : (subCandidates + dubCandidates)
            if let first = ordered.first {
                return first
            }
        }
        return nil
    }
}
