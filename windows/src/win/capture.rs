//! Whole-desktop capture with DXGI Desktop Duplication: every monitor on every adapter, no picker and no border.
//!
//! Power: `AcquireNextFrame(0)` returns at once with a timeout when nothing was presented since the last tick, so a
//! still screen costs one call per output. A changed frame is copied into a mip-chained texture and downscaled on the
//! GPU (`GenerateMips`); only the level a caller needs is read back to the CPU.

use windows::Win32::Foundation::{HMODULE, RECT};
use windows::Win32::Graphics::Direct3D::*;
use windows::Win32::Graphics::Direct3D11::*;
use windows::Win32::Graphics::Dxgi::Common::*;
use windows::Win32::Graphics::Dxgi::*;
use windows::core::{Interface, Result};

use crate::core::image::{ROTATE90, ROTATE180, ROTATE270, mip_count, mip_size, rotate_bgra};
use crate::core::vision::{Rect, unrotate_rect};

/// A CPU copy of one mip level, tightly packed BGRA.
pub struct Frame {
    pub width: u32,
    pub height: u32,
    pub data: Vec<u8>,
    /// The output's rectangle in desktop coordinates, to map windows into this image.
    pub desktop: RECT,
}

impl Frame {
    pub fn stride(&self) -> usize {
        self.width as usize * 4
    }

    /// Image pixels per desktop pixel.
    pub fn scale(&self) -> f64 {
        self.width as f64 / (self.desktop.right - self.desktop.left).max(1) as f64
    }

    /// A desktop rectangle clipped to this output and mapped to image pixels as (x, y, w, h), or `None` if it
    /// doesn't overlap enough to be worth looking at.
    pub fn map_rect(&self, r: RECT) -> Option<(u32, u32, u32, u32)> {
        let d = self.desktop;
        let (l, t, rr, b) = (r.left.max(d.left), r.top.max(d.top), r.right.min(d.right), r.bottom.min(d.bottom));
        let s = self.scale();
        let x = ((l - d.left) as f64 * s) as u32;
        let y = ((t - d.top) as f64 * s) as u32;
        let w = (((rr - l) as f64 * s) as u32).min(self.width.saturating_sub(x));
        let h = (((b - t) as f64 * s) as u32).min(self.height.saturating_sub(y));
        (w >= 64 && h >= 64).then_some((x, y, w, h))
    }
}

pub enum Grab {
    /// Nothing new was presented (pointer moves don't count).
    Unchanged,
    /// A new frame is on the GPU; read it with `read`.
    Changed,
    /// The duplication was lost (secure desktop, mode change, full-screen app). It is recreated on the next tick.
    Lost,
}

struct Output {
    device: ID3D11Device,
    ctx: ID3D11DeviceContext,
    output: IDXGIOutput1,
    dup: Option<IDXGIOutputDuplication>,
    /// DXGI_MODE_ROTATION of the monitor; the duplicated surface is unrotated.
    rotation: i32,
    desktop: RECT,
    /// The last changed frame and its mip chain: (texture, view, width, height, levels).
    mips: Option<(ID3D11Texture2D, ID3D11ShaderResourceView, u32, u32, u32)>,
    /// Reused for the model-level readback every changed tick: (texture, level).
    staging: Option<(ID3D11Texture2D, u32)>,
    /// Reused for every region readback (Marqo's crops and the closer look's copies): (texture, width, height), grown
    /// when a region needs more room. Regions are read at the mip level that leaves them 1–2x a model's input, so it
    /// settles at under 1000 px a side.
    region_staging: Option<(ID3D11Texture2D, u32, u32)>,
}

pub struct Capture {
    outputs: Vec<Output>,
}

impl Capture {
    /// Finds every output attached to the desktop and creates one D3D11 device per adapter that drives any of them,
    /// so hybrid-GPU laptops duplicate each monitor on its own GPU.
    pub fn new() -> Result<Capture> {
        let factory: IDXGIFactory1 = unsafe { CreateDXGIFactory1()? };
        let mut outputs = Vec::new();
        let mut a = 0;
        while let Ok(adapter) = unsafe { factory.EnumAdapters1(a) } {
            a += 1;
            let mut attached = Vec::new();
            let mut o = 0;
            while let Ok(output) = unsafe { adapter.EnumOutputs(o) } {
                o += 1;
                // One output that won't describe itself is skipped, not allowed to stop the others.
                let Ok(desc) = (unsafe { output.GetDesc() }) else { continue };
                if desc.AttachedToDesktop.as_bool()
                    && let Ok(o1) = output.cast::<IDXGIOutput1>()
                {
                    attached.push((o1, desc.DesktopCoordinates));
                }
            }
            if attached.is_empty() {
                continue;
            }
            let mut device = None;
            let mut ctx = None;
            let levels = [D3D_FEATURE_LEVEL_11_0, D3D_FEATURE_LEVEL_10_1, D3D_FEATURE_LEVEL_10_0];
            let created = unsafe {
                D3D11CreateDevice(
                    &adapter,
                    D3D_DRIVER_TYPE_UNKNOWN,
                    HMODULE::default(),
                    // Only the capture thread touches it, so skip the runtime's locking.
                    D3D11_CREATE_DEVICE_BGRA_SUPPORT | D3D11_CREATE_DEVICE_SINGLETHREADED,
                    Some(&levels),
                    D3D11_SDK_VERSION,
                    Some(&mut device),
                    None,
                    Some(&mut ctx),
                )
            };
            if created.is_err() {
                continue;
            }
            let (Some(device), Some(ctx)) = (device, ctx) else { continue };
            for (output, desktop) in attached {
                outputs.push(Output {
                    device: device.clone(),
                    ctx: ctx.clone(),
                    output,
                    dup: None,
                    rotation: 1,
                    desktop,
                    mips: None,
                    staging: None,
                    region_staging: None,
                });
            }
        }
        Ok(Capture { outputs })
    }

    pub fn len(&self) -> usize {
        self.outputs.len()
    }

    /// How many outputs currently have a working duplication.
    pub fn healthy(&self) -> usize {
        self.outputs.iter().filter(|o| o.dup.is_some()).count()
    }

    /// Checks output `i` for a new frame and, if there is one, downscales it on the GPU.
    pub fn grab(&mut self, i: usize) -> Grab {
        let o = &mut self.outputs[i];
        // A duplication is lost on every unlock, UAC prompt and mode change; re-create it once in the same tick so
        // those don't read as "can't see the screen".
        let mut retried = false;
        let (dup, info, resource) = loop {
            if o.dup.is_none() {
                match unsafe { o.output.DuplicateOutput(&o.device) } {
                    Ok(d) => {
                        o.rotation = unsafe { d.GetDesc() }.Rotation.0;
                        o.dup = Some(d);
                    }
                    Err(_) => return Grab::Lost,
                }
            }
            let dup = o.dup.clone().unwrap();
            let mut info = DXGI_OUTDUPL_FRAME_INFO::default();
            let mut resource: Option<IDXGIResource> = None;
            match unsafe { dup.AcquireNextFrame(0, &mut info, &mut resource) } {
                Ok(()) => break (dup, info, resource),
                Err(e) if e.code() == DXGI_ERROR_WAIT_TIMEOUT => return Grab::Unchanged,
                Err(_) => {
                    o.dup = None;
                    if retried {
                        return Grab::Lost;
                    }
                    retried = true;
                }
            }
        };
        let changed = info.LastPresentTime != 0;
        let copied = if changed {
            resource.and_then(|r| r.cast::<ID3D11Texture2D>().ok()).map(|t| o.copy_into_mips(&t))
        } else {
            None
        };
        // Release as soon as the copy is queued, so the compositor isn't held up.
        if unsafe { dup.ReleaseFrame() }.is_err() {
            o.dup = None;
            return Grab::Lost;
        }
        match copied {
            Some(Ok(())) => Grab::Changed,
            Some(Err(_)) => Grab::Lost,
            None => Grab::Unchanged,
        }
    }

    /// Size of output `i` in pixels (level 0), once a frame has been grabbed.
    pub fn size(&self, i: usize) -> Option<(u32, u32)> {
        self.outputs[i].mips.as_ref().map(|m| (m.2, m.3))
    }

    /// Mip levels allocated for output `i`, once a frame has been grabbed.
    pub fn levels(&self, i: usize) -> Option<u32> {
        self.outputs[i].mips.as_ref().map(|m| m.4)
    }

    /// Reads mip `level` of the last changed frame of output `i`. `keep` reuses the staging texture next time (the
    /// per-tick model read); otherwise it's released right away (the occasional OCR read, which is larger).
    pub fn read(&mut self, i: usize, level: u32, keep: bool) -> Result<Frame> {
        let o = &mut self.outputs[i];
        let Some((_, _, w, h, levels)) = o.mips else { return Err(windows::core::Error::empty()) };
        let level = level.min(levels - 1);
        let (lw, lh) = (mip_size(w, level), mip_size(h, level));
        let reused = matches!(&o.staging, Some((_, l)) if keep && *l == level);
        let staging = match &o.staging {
            Some((t, _)) if reused => t.clone(),
            _ => {
                let t = o.staging_texture(lw, lh)?;
                if keep {
                    o.staging = Some((t.clone(), level));
                }
                t
            }
        };
        let (data, width, height) = o.copy_out(&staging, level, None, lw, lh)?;
        drop(staging);
        if !reused {
            // A texture was dropped (the OCR read's, or the per-tick one at another level): free it now.
            o.flush();
        }
        Ok(Frame { width, height, data, desktop: o.desktop })
    }

    /// Reads just `rect` of mip `level` (upright coordinates at that level, as `read` returns them): a photo region at
    /// the detail its model needs, without reading back the whole screen at that size.
    pub fn read_region(&mut self, i: usize, level: u32, rect: Rect) -> Result<Frame> {
        let o = &mut self.outputs[i];
        let Some((_, _, w, h, levels)) = o.mips else { return Err(windows::core::Error::empty()) };
        let level = level.min(levels - 1);
        let (lw, lh) = (mip_size(w, level), mip_size(h, level));
        let (uw, uh) = if matches!(o.rotation, ROTATE90 | ROTATE270) { (lh, lw) } else { (lw, lh) };
        let (x, y) = (rect.0.min(uw - 1), rect.1.min(uh - 1));
        let clipped = (x, y, rect.2.min(uw - x).max(1), rect.3.min(uh - y).max(1));
        let (rx, ry, rw, rh) = unrotate_rect(clipped, uw, uh, o.rotation);
        let src = D3D11_BOX { left: rx, top: ry, front: 0, right: rx + rw, bottom: ry + rh, back: 1 };
        // One texture for every region, copied into its top-left corner, instead of a new one per read: Direct3D 11
        // only frees a released texture on the next Flush, and nothing else here flushes (no Present), so a texture
        // per closer look grew the process by 1–3 MB a look (Oct 25 on a PC, Freepik and MobileNet alike).
        let fits = matches!(&o.region_staging, Some((_, cw, ch)) if *cw >= rw && *ch >= rh);
        if !fits {
            let (cw, ch) = o.region_staging.as_ref().map_or((0, 0), |(_, w, h)| (*w, *h));
            let (nw, nh) = (cw.max(rw), ch.max(rh));
            o.region_staging = Some((o.staging_texture(nw, nh)?, nw, nh));
            o.flush();
        }
        let staging = o.region_staging.as_ref().map(|(t, ..)| t.clone()).expect("just set");
        let (data, width, height) = o.copy_out(&staging, level, Some(&src), rw, rh)?;
        Ok(Frame { width, height, data, desktop: RECT::default() })
    }

    /// Drops GPU copies and readback buffers while paused (locked, display off). Duplications are kept.
    pub fn release_buffers(&mut self) {
        for o in &mut self.outputs {
            o.mips = None;
            o.staging = None;
            o.region_staging = None;
            o.flush();
        }
    }
}

impl Output {
    /// Submits queued work and frees the resources released since the last flush.
    fn flush(&self) {
        unsafe { self.ctx.Flush() };
    }

    fn staging_texture(&self, width: u32, height: u32) -> Result<ID3D11Texture2D> {
        let desc = D3D11_TEXTURE2D_DESC {
            Width: width,
            Height: height,
            MipLevels: 1,
            ArraySize: 1,
            Format: DXGI_FORMAT_B8G8R8A8_UNORM,
            SampleDesc: DXGI_SAMPLE_DESC { Count: 1, Quality: 0 },
            Usage: D3D11_USAGE_STAGING,
            BindFlags: 0,
            CPUAccessFlags: D3D11_CPU_ACCESS_READ.0 as u32,
            MiscFlags: 0,
        };
        let mut t = None;
        unsafe { self.device.CreateTexture2D(&desc, None, Some(&mut t))? };
        Ok(t.unwrap())
    }

    /// Copies `src` (or the whole level) of the mip chain into `staging`, maps it, and returns tightly packed BGRA,
    /// turned upright for a rotated monitor.
    fn copy_out(
        &self,
        staging: &ID3D11Texture2D,
        level: u32,
        src: Option<&D3D11_BOX>,
        w: u32,
        h: u32,
    ) -> Result<(Vec<u8>, u32, u32)> {
        let Some((mips, ..)) = &self.mips else { return Err(windows::core::Error::empty()) };
        unsafe {
            self.ctx.CopySubresourceRegion(staging, 0, 0, 0, 0, mips, level, src.map(|b| b as *const D3D11_BOX));
            let mut mapped = D3D11_MAPPED_SUBRESOURCE::default();
            self.ctx.Map(staging, 0, D3D11_MAP_READ, 0, Some(&mut mapped))?;
            let row = w as usize * 4;
            let mut data = vec![0u8; row * h as usize];
            let p = mapped.pData as *const u8;
            for y in 0..h as usize {
                std::ptr::copy_nonoverlapping(p.add(y * mapped.RowPitch as usize), data.as_mut_ptr().add(y * row), row);
            }
            self.ctx.Unmap(staging, 0);
            // Portrait monitors: turn the pixels the way the monitor shows them, so window rectangles (desktop
            // coordinates) line up and the models and OCR see upright content. A landscape monitor (nearly all) hands
            // the buffer over as is: this runs on every changed tick and on each 8 MB OCR read.
            if matches!(self.rotation, ROTATE90 | ROTATE180 | ROTATE270) {
                Ok(rotate_bgra(&data, w, h, self.rotation))
            } else {
                Ok((data, w, h))
            }
        }
    }

    fn copy_into_mips(&mut self, frame: &ID3D11Texture2D) -> Result<()> {
        let mut fd = D3D11_TEXTURE2D_DESC::default();
        unsafe { frame.GetDesc(&mut fd) };
        let fits = matches!(&self.mips, Some((_, _, w, h, _)) if *w == fd.Width && *h == fd.Height);
        if !fits {
            let levels = mip_count(fd.Width, fd.Height);
            let desc = D3D11_TEXTURE2D_DESC {
                Width: fd.Width,
                Height: fd.Height,
                MipLevels: levels,
                ArraySize: 1,
                // Duplication through IDXGIOutput1 always hands out BGRA8, HDR displays included.
                Format: DXGI_FORMAT_B8G8R8A8_UNORM,
                SampleDesc: DXGI_SAMPLE_DESC { Count: 1, Quality: 0 },
                Usage: D3D11_USAGE_DEFAULT,
                BindFlags: (D3D11_BIND_RENDER_TARGET.0 | D3D11_BIND_SHADER_RESOURCE.0) as u32,
                CPUAccessFlags: 0,
                MiscFlags: D3D11_RESOURCE_MISC_GENERATE_MIPS.0 as u32,
            };
            let mut tex = None;
            unsafe { self.device.CreateTexture2D(&desc, None, Some(&mut tex))? };
            let tex = tex.unwrap();
            let mut srv = None;
            unsafe { self.device.CreateShaderResourceView(&tex, None, Some(&mut srv))? };
            self.mips = Some((tex, srv.unwrap(), fd.Width, fd.Height, levels));
            self.staging = None;
            self.region_staging = None;
            self.flush();
        }
        let (tex, srv, ..) = self.mips.as_ref().unwrap();
        unsafe {
            self.ctx.CopySubresourceRegion(tex, 0, 0, 0, 0, frame, 0, None);
            self.ctx.GenerateMips(srv);
        }
        Ok(())
    }
}
