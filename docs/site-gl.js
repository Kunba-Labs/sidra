// The site's light: one fragment shader, four looks. data-gl="0" fountain, "1" columns, "2" blend, "3" warp
// (streaks of light that fly out from the centre, on a clear ground, behind the hero's device while it is pinned).
// Each canvas draws only while it is on screen, and draws one still frame under reduced motion.
(function () {
  var FRAG = [
    'precision highp float;',
    'uniform vec2 r; uniform float t; uniform float mode;',
    'float h(vec2 p){return fract(sin(dot(p,vec2(127.1,311.7)))*43758.5453);}',
    'float n(vec2 p){vec2 i=floor(p),f=fract(p);f=f*f*(3.-2.*f);return mix(mix(h(i),h(i+vec2(1.,0.)),f.x),mix(h(i+vec2(0.,1.)),h(i+1.),f.x),f.y);}',
    'float fbm(vec2 p){float a=.5,s=0.;for(int i=0;i<5;i++){s+=a*n(p);p=p*2.03+7.1;a*=.5;}return s;}',
    // lilac, peach, orange, ochre: Sidra's gradient
    'vec3 ramp(float x){vec3 a=vec3(.84,.71,.95),b=vec3(.95,.64,.53),c=vec3(.91,.54,.31),d=vec3(.72,.60,.23);x=fract(x);',
    ' return x<.3?mix(a,b,x/.3):x<.55?mix(b,c,(x-.3)/.25):x<.8?mix(c,d,(x-.55)/.25):mix(d,a,(x-.8)/.2);}',
    'void main(){',
    ' vec2 uv=gl_FragCoord.xy/r;vec2 p=(gl_FragCoord.xy-vec2(.5*r.x,0.))/r.y;',
    ' vec3 col=vec3(.047,.055,.07);',
    ' if(mode>2.5){',
    '  vec2 c=(gl_FragCoord.xy-.5*r)/r.y;float rad=length(c);float ang=atan(c.y,c.x)/6.28318+.5;',
    '  vec3 l=vec3(0.);',
    '  for(int i=0;i<3;i++){float fi=float(i);float K=70.+40.*fi;float a=ang*K;float id=floor(a);float f=fract(a)-.5;',
    '   float rn=h(vec2(id,fi*7.+1.));float z=fract(rn*13.+t*(.22+.3*rn));',
    '   float head=z*z*1.25;float len=.03+.3*z*z;float d=(head-rad)/len;',
    '   float s=step(0.,d)*step(d,1.)*(1.-d)*exp(-f*f*(26.+60.*(1.-z)))*z*step(.5,h(vec2(id+.5,fi)));',
    '   l+=mix(ramp(rn+.03*t),vec3(1.),.35)*s;}',
    '  l+=ramp(.05*t)*exp(-rad*rad*5.)*.18;',
    '  l*=smoothstep(.06,.3,rad);',
    '  gl_FragColor=vec4(l,clamp(max(l.r,max(l.g,l.b)),0.,1.));return;',
    ' }',
    ' if(mode<.5){',
    '  vec3 c=vec3(0.);',
    '  for(int i=0;i<9;i++){float fi=float(i);float ang=(fi-4.)*.19+.05*sin(t*.35+fi*1.7);',
    '   float y=uv.y;float top=.92-.5*abs(ang);',
    '   float x=p.x-ang*y*1.5-ang*y*y*1.4;',
    '   float warp=fbm(vec2(x*5.+fi*3.,y*3.-t*.45))-.5;',
    '   float w=.02+.14*y*y+.03*y;float d=(x+warp*.12*y)/w;',
    '   float beam=exp(-d*d)*(1.-smoothstep(top-.35,top+.12,y))*smoothstep(0.,.06,y);',
    '   float flow=.55+.45*n(vec2(fi*9.,y*7.-t*1.1));',
    '   c+=ramp(fi/9.+.04*t+y*.25)*beam*flow;}',
    '  float mist=fbm(vec2(p.x*2.,uv.y*2.-t*.12))*smoothstep(.0,.5,uv.y)*(1.-smoothstep(.5,1.,uv.y))*exp(-p.x*p.x*2.5);',
    '  col+=c*.6+ramp(.1+.02*t)*mist*.16;',
    '  col+=vec3(.35,.84,.63)*exp(-p.x*p.x*30.)*exp(-uv.y*9.)*.5;',
    ' }else if(mode<1.5){',
    '  float x=uv.x*4.2+fbm(vec2(uv.x*2.2,uv.y*1.4-t*.07))*1.6;',
    '  float bands=pow(.5+.5*sin(x*3.14159+t*.12),2.5);',
    '  float rise=pow(1.-uv.y,1.4)*(.75+.5*fbm(vec2(uv.x*4.,uv.y*2.-t*.2)));',
    '  col+=ramp(uv.x*.7+.03*t+.15*fbm(uv*3.))*bands*rise*.95;',
    '  col+=vec3(.35,.84,.63)*pow(.5+.5*sin(x*3.14159+2.1),6.)*rise*.25;',
    ' }else{',
    '  vec2 q=uv+.25*(vec2(fbm(uv*1.6+t*.05),fbm(uv*1.6+9.-t*.04))-.5);',
    '  vec3 c=vec3(0.);float ws=0.;',
    '  for(int i=0;i<5;i++){float fi=float(i);vec2 o=vec2(.5+.38*sin(t*.11+fi*2.4),.5+.38*cos(t*.09+fi*1.7));',
    '   float w=exp(-dot(q-o,q-o)*5.);vec3 k=fi<3.5?ramp(fi*.27):vec3(.35,.84,.63);c+=k*w;ws+=w;}',
    '  col=mix(col,c/max(ws,.001)*.8,smoothstep(.05,1.1,ws)*.75);',
    ' }',
    ' float g=h(gl_FragCoord.xy+floor(t*14.)*17.3)-.5;',
    ' col+=g*.11*(.35+dot(col,vec3(.6)));',
    ' gl_FragColor=vec4(col,1.);}'
  ].join('\n');

  function start(canvas) {
    var clear = canvas.dataset.gl === '3';   // the warp is light alone: the page shows through it
    var gl = canvas.getContext('webgl', { antialias: false, alpha: clear, premultipliedAlpha: true });
    if (!gl) return;   // the CSS background under the canvas stays
    function sh(type, src) { var s = gl.createShader(type); gl.shaderSource(s, src); gl.compileShader(s); return s; }
    var pr = gl.createProgram();
    gl.attachShader(pr, sh(gl.VERTEX_SHADER, 'attribute vec2 a;void main(){gl_Position=vec4(a,0.,1.);}'));
    gl.attachShader(pr, sh(gl.FRAGMENT_SHADER, FRAG));
    gl.linkProgram(pr);
    if (!gl.getProgramParameter(pr, gl.LINK_STATUS)) return;
    gl.useProgram(pr);
    gl.bindBuffer(gl.ARRAY_BUFFER, gl.createBuffer());
    gl.bufferData(gl.ARRAY_BUFFER, new Float32Array([-1, -1, 3, -1, -1, 3]), gl.STATIC_DRAW);
    var a = gl.getAttribLocation(pr, 'a'); gl.enableVertexAttribArray(a); gl.vertexAttribPointer(a, 2, gl.FLOAT, false, 0, 0);
    var ur = gl.getUniformLocation(pr, 'r'), ut = gl.getUniformLocation(pr, 't'), um = gl.getUniformLocation(pr, 'mode');
    var mode = Number(canvas.dataset.gl), still = matchMedia('(prefers-reduced-motion: reduce)').matches;
    var seen = false, running = false, t0 = performance.now();
    function frame() {
      running = false;
      // The warp is fixed in the window, so it is always "on screen": it draws only while its layer shows.
      // Hidden, it stops; the scroll listener below starts it again.
      if (clear && getComputedStyle(canvas.parentNode).opacity === '0') return;
      // ponytail: 1 canvas pixel per CSS pixel; the grain hides it. Use devicePixelRatio if it ever looks soft.
      var w = canvas.clientWidth, hh = canvas.clientHeight;
      if (w && hh && (canvas.width !== w || canvas.height !== hh)) { canvas.width = w; canvas.height = hh; }
      gl.viewport(0, 0, canvas.width, canvas.height);
      gl.uniform2f(ur, canvas.width, canvas.height); gl.uniform1f(ut, still ? 8 : (performance.now() - t0) / 1000 + 8); gl.uniform1f(um, mode);
      gl.drawArrays(gl.TRIANGLES, 0, 3);
      canvas.classList.add('on');
      if (seen && !still && !canvas.stopped) { running = true; requestAnimationFrame(frame); }
    }
    canvas.go = function () { if (seen && !running) frame(); };   // the section's pause button stops and starts it
    new IntersectionObserver(function (e) { seen = e[0].isIntersecting; if (seen && !running) frame(); }).observe(canvas);
    // Only the scroll shows its layer. The next frame, not this event: the scroll's own style is not in yet.
    if (clear) addEventListener('scroll', function () { if (seen && !running && !canvas.stopped) { running = true; requestAnimationFrame(frame); } }, { passive: true });
  }
  document.querySelectorAll('canvas[data-gl]').forEach(start);

  // Clips and moving backgrounds: none plays under reduced motion. A click on a clip pauses it, and each clip has
  // a labelled button for the keyboard and for screen readers. The button shows only on focus.
  var calm = matchMedia('(prefers-reduced-motion: reduce)').matches;
  document.querySelectorAll('video[autoplay]').forEach(function (v) {
    if (calm) { v.removeAttribute('autoplay'); v.pause(); }
    if (v.classList.contains('plate')) return;   // backgrounds: one button for each section, below
    if (v.classList.contains('board')) {   // the hero's second clip, over the first: it stops and plays with the first
      var first = v.parentNode.querySelector('video');
      first.addEventListener('pause', function () { v.pause(); }); first.addEventListener('play', function () { v.play(); });
      return;
    }
    var b = document.createElement('button');
    b.className = 'pause'; b.type = 'button';
    function show() { b.textContent = v.paused ? 'Play clip' : 'Pause clip'; b.setAttribute('aria-pressed', String(v.paused)); }
    function toggle() { if (v.paused) v.play(); else v.pause(); }
    b.onclick = toggle; v.onclick = toggle;
    v.addEventListener('play', show); v.addEventListener('pause', show);
    show(); v.parentNode.appendChild(b);
  });

  // Moving backgrounds: one button for each section stops all its plates. Like the clip buttons, it shows on focus.
  document.querySelectorAll('section').forEach(function (sec) {
    var plates = sec.querySelectorAll('video.plate');
    if (!plates.length) return;
    var b = document.createElement('button');
    b.className = 'pause bg'; b.type = 'button';
    function show() { b.textContent = plates[0].paused ? 'Play background' : 'Pause background'; b.setAttribute('aria-pressed', String(plates[0].paused)); }
    // The section's light (the shader canvases) stops with its plates.
    b.onclick = function () {
      var stop = !plates[0].paused; plates.forEach(function (v) { if (stop) v.pause(); else v.play(); });
      sec.querySelectorAll('canvas[data-gl]').forEach(function (c) { c.stopped = stop; if (!stop && c.go) c.go(); });
    };
    plates[0].addEventListener('play', show); plates[0].addEventListener('pause', show);
    show(); sec.appendChild(b);
  });
})();
