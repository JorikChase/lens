* we must create a macos tahoe glassmorphism lens program named "lens"
> we must use c++/metal to render the lens

* we create floating lens frames which refract the pixels underneath
> rounded rectangles lens frames

* the app refracts/disperses arbitrary pixels on the screen (like sticky notes) floating as the top window like a lens that can be moved around to inspect the screen pixels

* we create glass lens rectangles with macos tahoe dispersion, refraction and saturation

* for lens controls we use:
"""
  <!DOCTYPE html>
<html lang="en">
<head>
    <meta charset="UTF-8">
    <meta name="viewport" content="width=device-width, initial-scale=1.0, user-scalable=no">
    <title>White Frames</title>
    <style>
        body, html, #goo, #ui { margin: 0; padding: 0; width: 100%; height: 100%; overflow: hidden; background: #000; }
        #goo, #ui { position: absolute; top: 0; left: 0; }
        #goo { filter: url('#f'); pointer-events: none; }
        #ui { z-index: 1; }
        .frame { position: absolute; background: #fff; box-sizing: border-box; touch-action: none; cursor: grab; }
        .frame.dragging { cursor: grabbing; }
        .ghost { position: absolute; background: #fff; opacity: 0.5; filter: blur(0px); }
        .handle { position: absolute; width: 30px; height: 30px; display: none; z-index: 20; }
        .frame.sel .handle { display: block; }
        .nw { top: -15px; left: -15px; cursor: nwse-resize; }
        .ne { top: -15px; right: -15px; cursor: nesw-resize; }
        .sw { bottom: -15px; left: -15px; cursor: nesw-resize; }
        .se { bottom: -15px; right: -15px; cursor: nwse-resize; }
    </style>
</head>
<body>
    <svg style="position: absolute; width: 0; height: 0;">
        <defs>
            <filter id="f">
                <feColorMatrix in="SourceGraphic" values="1 0 0 0 0 0 1 0 0 0 0 0 1 0 0 0 0 0 100 -60" result="t" />
                <feGaussianBlur in="t" stdDeviation="0.8" />
            </filter>
        </defs>
    </svg>
    <div id="goo"></div><div id="ui"></div>
    <script>
        const s = { m: '', f: null, x: 0, y: 0, l: 0, t: 0, w: 0, h: 0, hdl: null };
        const ui = document.getElementById('ui'), goo = document.getElementById('goo');

        const sync = (f) => {
            const g = f._g;
            g.style.cssText = `left:${f.style.left};top:${f.style.top};width:${f.style.width};height:${f.style.height};border-radius:${f.style.borderRadius};--blur:${f.dataset.r}px`;
            g.style.filter = `blur(${f.dataset.r}px)`;
        };

        window.onmousedown = (e) => {
            const t = e.target;
            if (s.f) s.f.classList.remove('sel');
            
            if (t.className.includes('handle')) {
                s.m = 'R'; s.hdl = t.dataset.p;
            } else if (t.closest('.frame')) {
                s.m = 'M'; s.f = t.closest('.frame');
                s.f.classList.add('sel');
                ui.appendChild(s.f); goo.appendChild(s.f._g); // Bring to front
            } else {
                s.m = 'D';
                const f = document.createElement('div'), g = document.createElement('div');
                f.className = 'frame sel'; f.dataset.r = 0;
                f.style.left = e.clientX + 'px'; f.style.top = e.clientY + 'px';
                g.className = 'ghost'; f._g = g;
                ['nw','ne','sw','se'].forEach(p => {
                    const h = document.createElement('div');
                    h.className = 'handle ' + p; h.dataset.p = p; f.appendChild(h);
                });
                ui.appendChild(f); goo.appendChild(g); s.f = f;
            }
            
            if (s.f) {
                s.x = e.clientX; s.y = e.clientY;
                s.l = s.f.offsetLeft; s.t = s.f.offsetTop;
                s.w = s.f.offsetWidth; s.h = s.f.offsetHeight;
                if(s.m === 'M') s.f.classList.add('dragging');
            }
        };

        window.onmousemove = (e) => {
            if (!s.m) return;
            const dx = e.clientX - s.x, dy = e.clientY - s.y;
            
            if (s.m === 'D') {
                s.f.style.width = Math.abs(dx) + 'px'; s.f.style.height = Math.abs(dy) + 'px';
                s.f.style.left = (dx < 0 ? e.clientX : s.x) + 'px';
                s.f.style.top = (dy < 0 ? e.clientY : s.y) + 'px';
            } else if (s.m === 'M') {
                s.f.style.left = (s.l + dx) + 'px'; s.f.style.top = (s.t + dy) + 'px';
            } else if (s.m === 'R') {
                let w = s.w, h = s.h, l = s.l, t = s.t;
                if (s.hdl.includes('e')) w += dx;
                if (s.hdl.includes('s')) h += dy;
                if (s.hdl.includes('w')) { w -= dx; l += dx; }
                if (s.hdl.includes('n')) { h -= dy; t += dy; }
                if (w > 20) { s.f.style.width = w + 'px'; s.f.style.left = l + 'px'; }
                if (h > 20) { s.f.style.height = h + 'px'; s.f.style.top = t + 'px'; }
            }
            sync(s.f);
        };

        window.onmouseup = () => {
            if (s.m === 'D' && parseFloat(s.f.style.width) < 10) { s.f.remove(); s.f._g.remove(); s.f = null; }
            if (s.f) s.f.classList.remove('dragging');
            s.m = '';
        };

        window.onwheel = (e) => {
            if (!s.f) return;
            let r = parseFloat(s.f.dataset.r) - e.deltaY * 0.5;
            s.f.dataset.r = Math.max(0, Math.min(40, r));
            s.f.style.borderRadius = s.f.dataset.r + 'px';
            sync(s.f);
        };

        window.onkeydown = (e) => {
            if ((e.key == 'Backspace' || e.key == 'Delete') && s.f) {
                s.f._g.remove(); s.f.remove(); s.f = null;
            }
        };
    </script>
</body>
</html>
"""

* for merging shapes, we use:
"""
  <!DOCTYPE html>
<html lang="en">
<head>
    <meta charset="UTF-8">
    <style>body{margin:0;overflow:hidden;background:#000}canvas{display:block;width:100vw;height:100vh}</style>
</head>
<body>
    <canvas id="glcanvas"></canvas>
    <script id="vs" type="x-shader/x-vertex">
        attribute vec2 position;
        void main(){gl_Position=vec4(position,0.,1.);}
    </script>
    <script id="fs" type="x-shader/x-fragment">
        precision highp float;
        uniform vec2 u_resolution;
        uniform vec2 u_mouse;
        uniform float u_time;

        float sdBox(vec2 p, vec2 b) {
            vec2 d = abs(p) - b;
            return length(max(d, 0.0)) + min(max(d.x, d.y), 0.0);
        }

        float smin(float a, float b, float k) {
            float h = clamp(0.5 + 0.5 * (b - a) / k, 0.0, 1.0);
            return mix(b, a, h) - k * h * (1.0 - h);
        }

        float map(vec2 p) {
            vec2 boxSize = vec2(0.3, 0.2);
            float dSharp = sdBox(p - vec2(-0.4, 0.0), boxSize);
            
            float radius = 0.05 + 0.04 * sin(u_time * 2.0);
            vec2 m = (u_mouse / u_resolution) * 2.0 - 1.0;
            m.x *= u_resolution.x / u_resolution.y;
            if(u_mouse.x == 0. && u_mouse.y == 0.) m = vec2(0.4, 0.0);
            
            float dRound = sdBox(p - m, boxSize - radius) - radius;
            return smin(dSharp, dRound, 0.15);
        }

        void main() {
            vec2 uv = (gl_FragCoord.xy - 0.5 * u_resolution.xy) / u_resolution.y;
            float d = map(uv);
            vec3 col = (d > 0.0) ? vec3(0.1, 0.1, 0.2) : vec3(0.65, 0.3, 0.1);
            col *= 1.0 - exp(-6.0 * abs(d));
            col *= 0.8 + 0.2 * cos(120.0 * d);
            col = mix(col, vec3(1.0), 1.0 - smoothstep(0.0, 0.005, abs(d)));
            col += vec3(0.0, 1.0, 0.8) * 0.01 / (abs(d) + 0.01);
            gl_FragColor = vec4(col, 1.0);
        }
    </script>
    <script>
        (function() {
            const canvas = document.getElementById('glcanvas');
            const gl = canvas.getContext('webgl');
            const vs = gl.createShader(gl.VERTEX_SHADER);
            gl.shaderSource(vs, document.getElementById('vs').text);
            gl.compileShader(vs);
            const fs = gl.createShader(gl.FRAGMENT_SHADER);
            gl.shaderSource(fs, document.getElementById('fs').text);
            gl.compileShader(fs);
            const p = gl.createProgram();
            gl.attachShader(p, vs);
            gl.attachShader(p, fs);
            gl.linkProgram(p);
            gl.useProgram(p);

            gl.bindBuffer(gl.ARRAY_BUFFER, gl.createBuffer());
            gl.bufferData(gl.ARRAY_BUFFER, new Float32Array([-1,-1,1,-1,-1,1,-1,1,1,-1,1,1]), gl.STATIC_DRAW);
            const pl = gl.getAttribLocation(p, "position");
            gl.enableVertexAttribArray(pl);
            gl.vertexAttribPointer(pl, 2, gl.FLOAT, false, 0, 0);

            const uRes = gl.getUniformLocation(p, "u_resolution");
            const uMouse = gl.getUniformLocation(p, "u_mouse");
            const uTime = gl.getUniformLocation(p, "u_time");

            let mx = 0, my = 0;
            const setMouse = (x, y) => {
                const r = canvas.getBoundingClientRect();
                mx = x - r.left; my = canvas.height - (y - r.top);
            };
            window.addEventListener('mousemove', e => setMouse(e.clientX, e.clientY));
            window.addEventListener('touchmove', e => { e.preventDefault(); setMouse(e.touches[0].clientX, e.touches[0].clientY); }, {passive: false});
            
            const loop = (t) => {
                canvas.width = window.innerWidth;
                canvas.height = window.innerHeight;
                gl.viewport(0, 0, canvas.width, canvas.height);
                gl.uniform2f(uRes, canvas.width, canvas.height);
                gl.uniform2f(uMouse, mx, my);
                gl.uniform1f(uTime, t * 0.001);
                gl.drawArrays(gl.TRIANGLES, 0, 6);
                requestAnimationFrame(loop);
            };
            requestAnimationFrame(loop);
        })();
    </script>
</body>
</html>
"""

* analyze macos 26 tahoe/ios 26 glass lens effects

* propose an optimized solution

* only proceed if user agrees with the plan