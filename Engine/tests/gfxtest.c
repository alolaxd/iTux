/* SPDX-License-Identifier: GPL-2.0-or-later */
/* Direct3D 11 test: a window, a device, a spinning triangle, pixels read back, frames timed.
   gfxtest.exe [frames] [width height]; "gfxtest.exe compile" writes the shader bytecode header (needs d3dcompiler). */
#define COBJMACROS
#define INITGUID
#include <windows.h>
#include <d3d11.h>
#include <dxgi1_2.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <math.h>

static const char hlsl[] =
  "cbuffer C : register(b0) { float4 r; };\n"
  "struct V { float4 p : SV_Position; float3 c : COLOR; };\n"
  "V vs(float2 p : POSITION, float3 c : COLOR) { V o; o.p = float4(p.x*r.x-p.y*r.y, p.x*r.y+p.y*r.x, 0, 1); o.c = c; return o; }\n"
  "float4 ps(V i) : SV_Target { return float4(i.c, 1); }\n";
#ifndef GFX_COMPILE
#include "gfxshaders.h"
#endif

static int failed;
static void say(const char *f, ...) {
  char b[300];
  va_list a;
  va_start(a, f);
  vsnprintf(b, sizeof b, f, a);
  va_end(a);
  fputs(b, stdout);
  fflush(stdout);
}
static void check(const char *n, int ok, const char *f, ...) {
  char b[200];
  va_list a;
  va_start(a, f);
  vsnprintf(b, sizeof b, f, a);
  va_end(a);
  say("gfx %-9s %s  %s\n", n, ok ? "ok  " : "FAIL", b);
  failed += !ok;
}

#ifdef GFX_COMPILE
#include <d3dcompiler.h>
static int compile(FILE *f, const char *entry, const char *target, const char *name) {
  ID3DBlob *b = NULL, *e = NULL;
  HRESULT hr = D3DCompile(hlsl, sizeof hlsl - 1, "gfx", NULL, NULL, entry, target, 0, 0, &b, &e);
  if (FAILED(hr)) { say("compile %s: %08lx %s\n", entry, hr, e ? (char *)ID3D10Blob_GetBufferPointer(e) : ""); return 1; }
  unsigned char *p = ID3D10Blob_GetBufferPointer(b);
  SIZE_T n = ID3D10Blob_GetBufferSize(b);
  fprintf(f, "static const unsigned char %s[%u] = {", name, (unsigned)n);
  for (SIZE_T i = 0; i < n; i++) fprintf(f, "%s%u,", i % 24 ? "" : "\n", p[i]);
  fprintf(f, "\n};\n");
  say("compiled %s: %u bytes\n", entry, (unsigned)n);
  return 0;
}
int main(int argc, char **argv) {
  FILE *f = fopen(argv[1], "wb");
  fprintf(f, "/* SPDX-License-Identifier: GPL-2.0-or-later */\n/* Compiled from the HLSL in gfxtest.c by Wine's d3dcompiler. */\n");
  int r = compile(f, "vs", "vs_4_0", "gfx_vs") | compile(f, "ps", "ps_4_0", "gfx_ps");
  fclose(f);
  return r;
}
#else
static LRESULT CALLBACK wndproc(HWND h, UINT m, WPARAM w, LPARAM l) { return DefWindowProcA(h, m, w, l); }
int main(int argc, char **argv) {
  int frames = argc > 1 ? atoi(argv[1]) : 60, w = argc > 3 ? atoi(argv[2]) : 960, h = argc > 3 ? atoi(argv[3]) : 540;
  WNDCLASSA wc = {.lpfnWndProc = wndproc, .hInstance = GetModuleHandleA(NULL), .lpszClassName = "gfxtest"};
  RegisterClassA(&wc);
  RECT rc = {0, 0, w, h};
  AdjustWindowRect(&rc, WS_POPUP, FALSE);
  HWND wnd = CreateWindowA("gfxtest", "gfxtest", WS_POPUP | WS_VISIBLE, 0, 0, rc.right - rc.left, rc.bottom - rc.top, NULL, NULL, wc.hInstance, NULL);
  RECT cr = {0};
  if (wnd) GetClientRect(wnd, &cr);
  check("window", wnd != NULL, "%p, client %ldx%ld, error %lu", wnd, cr.right, cr.bottom, wnd ? 0 : GetLastError());
  if (!wnd) return 1;

  DXGI_SWAP_CHAIN_DESC sd = {.BufferDesc = {.Width = w, .Height = h, .Format = DXGI_FORMAT_B8G8R8A8_UNORM}, .SampleDesc = {1, 0},
    .BufferUsage = DXGI_USAGE_RENDER_TARGET_OUTPUT, .BufferCount = 2, .OutputWindow = wnd, .Windowed = TRUE, .SwapEffect = DXGI_SWAP_EFFECT_FLIP_DISCARD};
  ID3D11Device *dev = NULL;
  ID3D11DeviceContext *ctx = NULL;
  IDXGISwapChain *sc = NULL;
  D3D_FEATURE_LEVEL want[] = {D3D_FEATURE_LEVEL_11_1, D3D_FEATURE_LEVEL_11_0}, fl = 0;
  HRESULT hr = D3D11CreateDeviceAndSwapChain(NULL, D3D_DRIVER_TYPE_HARDWARE, NULL, 0, want, 2, D3D11_SDK_VERSION, &sd, &sc, &dev, &fl, &ctx);
  check("device", SUCCEEDED(hr) && dev && sc, "result %08lx, feature level %x", hr, fl);
  if (FAILED(hr)) return 1;
  IDXGIDevice *dd = NULL;
  IDXGIAdapter *ad = NULL;
  DXGI_ADAPTER_DESC adesc = {0};
  if (SUCCEEDED(ID3D11Device_QueryInterface(dev, &IID_IDXGIDevice, (void **)&dd)) && SUCCEEDED(IDXGIDevice_GetAdapter(dd, &ad))) {
    IDXGIAdapter_GetDesc(ad, &adesc);
    say("gfx note: GPU %ls, %u MB\n", adesc.Description, (unsigned)(adesc.DedicatedVideoMemory >> 20));
  }
  UINT bc = 0;
  ID3D11Device_CheckFormatSupport(dev, DXGI_FORMAT_BC1_UNORM, &bc);
  say("gfx note: BC1 textures %s\n", bc & D3D11_FORMAT_SUPPORT_TEXTURE2D ? "supported" : "NOT supported");

  ID3D11VertexShader *vs = NULL;
  ID3D11PixelShader *ps = NULL;
  ID3D11InputLayout *il = NULL;
  ID3D11Buffer *vb = NULL, *cb = NULL;
  D3D11_INPUT_ELEMENT_DESC ie[] = {{"POSITION", 0, DXGI_FORMAT_R32G32_FLOAT, 0, 0, D3D11_INPUT_PER_VERTEX_DATA, 0}, {"COLOR", 0, DXGI_FORMAT_R32G32B32_FLOAT, 0, 8, D3D11_INPUT_PER_VERTEX_DATA, 0}};
  float verts[] = {0, 0.8f, 1, 0, 0, 0.7f, -0.4f, 0, 1, 0, -0.7f, -0.4f, 0, 0, 1};
  D3D11_BUFFER_DESC bd = {.ByteWidth = sizeof verts, .Usage = D3D11_USAGE_DEFAULT, .BindFlags = D3D11_BIND_VERTEX_BUFFER}, cd = {.ByteWidth = 16, .Usage = D3D11_USAGE_DYNAMIC, .BindFlags = D3D11_BIND_CONSTANT_BUFFER, .CPUAccessFlags = D3D11_CPU_ACCESS_WRITE};
  D3D11_SUBRESOURCE_DATA init = {.pSysMem = verts};
  HRESULT h1 = ID3D11Device_CreateVertexShader(dev, gfx_vs, sizeof gfx_vs, NULL, &vs), h2 = ID3D11Device_CreatePixelShader(dev, gfx_ps, sizeof gfx_ps, NULL, &ps),
          h3 = ID3D11Device_CreateInputLayout(dev, ie, 2, gfx_vs, sizeof gfx_vs, &il), h4 = ID3D11Device_CreateBuffer(dev, &bd, &init, &vb), h5 = ID3D11Device_CreateBuffer(dev, &cd, NULL, &cb);
  check("shaders", !(FAILED(h1) || FAILED(h2) || FAILED(h3) || FAILED(h4) || FAILED(h5)), "%08lx %08lx %08lx %08lx %08lx", h1, h2, h3, h4, h5);
  if (failed) return 1;

  ID3D11Texture2D *bb = NULL, *st = NULL;
  ID3D11RenderTargetView *rtv = NULL;
  hr = IDXGISwapChain_GetBuffer(sc, 0, &IID_ID3D11Texture2D, (void **)&bb);
  if (SUCCEEDED(hr)) hr = ID3D11Device_CreateRenderTargetView(dev, (ID3D11Resource *)bb, NULL, &rtv);
  D3D11_TEXTURE2D_DESC td = {0};
  if (SUCCEEDED(hr)) { ID3D11Texture2D_GetDesc(bb, &td); td.Usage = D3D11_USAGE_STAGING; td.BindFlags = 0; td.CPUAccessFlags = D3D11_CPU_ACCESS_READ; td.MiscFlags = 0; hr = ID3D11Device_CreateTexture2D(dev, &td, NULL, &st); }
  check("target", SUCCEEDED(hr), "%08lx, back buffer %ux%u", hr, td.Width, td.Height);
  if (failed) return 1;

  LARGE_INTEGER t0, t1, q;
  QueryPerformanceFrequency(&q);
  int presented = 0;
  QueryPerformanceCounter(&t0);
  for (int i = 0; i < frames; i++) {
    MSG msg;
    while (PeekMessageA(&msg, NULL, 0, 0, PM_REMOVE)) DispatchMessageA(&msg);
    float a = i == 0 ? 0 : i * 0.02f, blue[] = {0, 0, 0.25f, 1};
    D3D11_MAPPED_SUBRESOURCE m;
    if (SUCCEEDED(ID3D11DeviceContext_Map(ctx, (ID3D11Resource *)cb, 0, D3D11_MAP_WRITE_DISCARD, 0, &m))) {
      float r[4] = {cosf(a), sinf(a), 0, 0};
      memcpy(m.pData, r, sizeof r);
      ID3D11DeviceContext_Unmap(ctx, (ID3D11Resource *)cb, 0);
    }
    D3D11_VIEWPORT vp = {0, 0, (float)td.Width, (float)td.Height, 0, 1};
    UINT stride = 20, off = 0;
    ID3D11DeviceContext_OMSetRenderTargets(ctx, 1, &rtv, NULL);
    ID3D11DeviceContext_ClearRenderTargetView(ctx, rtv, blue);
    ID3D11DeviceContext_RSSetViewports(ctx, 1, &vp);
    ID3D11DeviceContext_IASetInputLayout(ctx, il);
    ID3D11DeviceContext_IASetPrimitiveTopology(ctx, D3D11_PRIMITIVE_TOPOLOGY_TRIANGLELIST);
    ID3D11DeviceContext_IASetVertexBuffers(ctx, 0, 1, &vb, &stride, &off);
    ID3D11DeviceContext_VSSetShader(ctx, vs, NULL, 0);
    ID3D11DeviceContext_VSSetConstantBuffers(ctx, 0, 1, &cb);
    ID3D11DeviceContext_PSSetShader(ctx, ps, NULL, 0);
    ID3D11DeviceContext_Draw(ctx, 3, 0);
    if (i == 0) {
      ID3D11DeviceContext_CopyResource(ctx, (ID3D11Resource *)st, (ID3D11Resource *)bb);
      hr = ID3D11DeviceContext_Map(ctx, (ID3D11Resource *)st, 0, D3D11_MAP_READ, 0, &m);
      if (SUCCEEDED(hr)) {
        unsigned *corner = (unsigned *)((char *)m.pData + m.RowPitch * 4) + 4, *mid = (unsigned *)((char *)m.pData + m.RowPitch * (td.Height / 2)) + td.Width / 2;
        unsigned c = *corner, d = *mid;
        ID3D11DeviceContext_Unmap(ctx, (ID3D11Resource *)st, 0);
        int lit = (d & 0xff) > 20 && (d >> 8 & 0xff) > 20 && (d >> 16 & 0xff) > 20;
        check("pixels", (c & 0xffffff) == 0x000040 && lit, "corner %08x (want xx000040), middle %08x", c, d);
      } else check("pixels", 0, "read back %08lx", hr);
      QueryPerformanceCounter(&t0);
    }
    hr = IDXGISwapChain_Present(sc, 0, 0);
    if (SUCCEEDED(hr)) presented++;
  }
  QueryPerformanceCounter(&t1);
  double s = (double)(t1.QuadPart - t0.QuadPart) / q.QuadPart;
  check("present", presented == frames, "%d of %d frames, last result %08lx", presented, frames, hr);
  say("gfx note: %d frames at %ux%u in %.2f s = %.1f FPS\n", frames - 1, td.Width, td.Height, s, (frames - 1) / s);
  say(failed ? "gfx FAIL\n" : "gfx PASS\n");
  fflush(stdout);
  ExitProcess(failed ? 1 : 42);
}
#endif
