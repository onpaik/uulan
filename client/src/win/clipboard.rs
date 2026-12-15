//! Windows clipboard access: plain text (CF_UNICODETEXT), images ("PNG" + CF_DIB) and, for
//! copy-paste of files, a file list (CF_HDROP).

use crate::proto::{is_png, CLIP_IMAGE_MAX};
use windows::core::{w, Interface};
use windows::Win32::Foundation::{GlobalFree, HANDLE, HGLOBAL, HWND, S_FALSE, S_OK};
use windows::Win32::Graphics::Gdi::{BITMAPINFOHEADER, BI_RGB, HBITMAP, HPALETTE};
use windows::Win32::Graphics::Imaging::*;
use windows::Win32::System::Com::StructuredStorage::{CreateStreamOnHGlobal, GetHGlobalFromStream};
use windows::Win32::System::Com::{
    CoCreateInstance, CoInitializeEx, CoUninitialize, CLSCTX_INPROC_SERVER, COINIT_APARTMENTTHREADED,
};
use windows::Win32::System::DataExchange::*;
use windows::Win32::System::Memory::{GlobalAlloc, GlobalLock, GlobalSize, GlobalUnlock, GMEM_MOVEABLE};
use windows::Win32::System::Ole::CF_UNICODETEXT;

const CF_BITMAP_ID: u32 = 2;
const CF_DIB_ID: u32 = 8;
const CF_HDROP_ID: u32 = 15;
const CF_DIBV5_ID: u32 = 17;
/// 防止畸形压缩炸弹：解码后单图像素缓冲上限 256 MiB。
const MAX_DECODED_BYTES: u64 = 256 << 20;

/// The clipboard may be held by another app for a moment: retry briefly.
unsafe fn open(hwnd: HWND) -> bool {
    for _ in 0..10 {
        if OpenClipboard(hwnd).is_ok() {
            return true;
        }
        std::thread::sleep(std::time::Duration::from_millis(5));
    }
    false
}

pub fn get_text(hwnd: HWND) -> Option<String> {
    unsafe {
        if IsClipboardFormatAvailable(CF_UNICODETEXT.0 as u32).is_err() || !open(hwnd) {
            return None;
        }
        let mut out = None;
        if let Ok(h) = GetClipboardData(CF_UNICODETEXT.0 as u32) {
            let g = HGLOBAL(h.0);
            let max_units = (GlobalSize(g) / 2).min(4 << 20);
            let p = GlobalLock(g) as *const u16;
            if !p.is_null() {
                let mut n = 0usize;
                while n < max_units && *p.add(n) != 0 {
                    n += 1;
                }
                out = Some(String::from_utf16_lossy(std::slice::from_raw_parts(p, n)));
                let _ = GlobalUnlock(g);
            }
        }
        let _ = CloseClipboard();
        // Windows line endings -> Mac.
        out.map(|s| s.replace("\r\n", "\n"))
    }
}

/// Returns the clipboard sequence number after our write (to ignore our own update).
pub fn set_text(hwnd: HWND, text: &str) -> Option<u32> {
    let text = text.replace("\r\n", "\n").replace('\n', "\r\n");
    let wide: Vec<u16> = text.encode_utf16().chain(std::iter::once(0)).collect();
    unsafe {
        if !open(hwnd) {
            return None;
        }
        let _ = EmptyClipboard();
        let mut ok = false;
        if let Ok(g) = GlobalAlloc(GMEM_MOVEABLE, wide.len() * 2) {
            let p = GlobalLock(g) as *mut u16;
            if !p.is_null() {
                std::ptr::copy_nonoverlapping(wide.as_ptr(), p, wide.len());
                let _ = GlobalUnlock(g);
                // On success the clipboard owns the memory.
                ok = SetClipboardData(CF_UNICODETEXT.0 as u32, HANDLE(g.0)).is_ok();
            }
            if !ok {
                let _ = GlobalFree(g);
            }
        }
        let _ = CloseClipboard();
        ok.then(|| GetClipboardSequenceNumber())
    }
}

/// Puts `paths` on the clipboard as copied files (CF_HDROP, "Preferred DropEffect" = copy), as
/// Explorer's Ctrl+C does. Returns the sequence number after our write.
pub fn set_files(hwnd: HWND, paths: &[std::path::PathBuf]) -> Option<u32> {
    use std::os::windows::ffi::OsStrExt;
    use windows::core::w;
    // DROPFILES { pFiles, pt, fNC, fWide } then the paths, each 0-terminated, and one more 0.
    let mut list: Vec<u16> = Vec::new();
    for p in paths {
        list.extend(p.as_os_str().encode_wide());
        list.push(0);
    }
    list.push(0);
    const HEAD: usize = 20;
    let bytes = HEAD + list.len() * 2;
    unsafe {
        if !open(hwnd) {
            return None;
        }
        let _ = EmptyClipboard();
        let mut ok = false;
        if let Ok(g) = GlobalAlloc(GMEM_MOVEABLE, bytes) {
            let p = GlobalLock(g) as *mut u8;
            if !p.is_null() {
                std::ptr::write_bytes(p, 0, HEAD);
                std::ptr::copy_nonoverlapping((HEAD as u32).to_le_bytes().as_ptr(), p, 4);
                std::ptr::copy_nonoverlapping(1u32.to_le_bytes().as_ptr(), p.add(16), 4); // fWide
                std::ptr::copy_nonoverlapping(list.as_ptr() as *const u8, p.add(HEAD), list.len() * 2);
                let _ = GlobalUnlock(g);
                ok = SetClipboardData(15 /* CF_HDROP */, HANDLE(g.0)).is_ok();
            }
            if !ok {
                let _ = GlobalFree(g);
            }
        }
        if ok {
            let effect = RegisterClipboardFormatW(w!("Preferred DropEffect"));
            if let Ok(g) = GlobalAlloc(GMEM_MOVEABLE, 4) {
                let p = GlobalLock(g) as *mut u32;
                let mut effect_ok = false;
                if !p.is_null() {
                    *p = 1; // DROPEFFECT_COPY
                    let _ = GlobalUnlock(g);
                    effect_ok = SetClipboardData(effect, HANDLE(g.0)).is_ok();
                }
                if !effect_ok {
                    let _ = GlobalFree(g);
                }
            }
        }
        let _ = CloseClipboard();
        ok.then(|| GetClipboardSequenceNumber())
    }
}

/// Empties the clipboard (what we put there is no longer valid).
pub fn clear(hwnd: HWND) {
    unsafe {
        if open(hwnd) {
            let _ = EmptyClipboard();
            let _ = CloseClipboard();
        }
    }
}

/// Files copied (CF_HDROP) are on the clipboard; cheap (does not open it).
pub fn has_files() -> bool {
    unsafe { IsClipboardFormatAvailable(CF_HDROP_ID).is_ok() }
}

fn png_format_id() -> u32 {
    static ID: std::sync::OnceLock<u32> = std::sync::OnceLock::new();
    *ID.get_or_init(|| unsafe { RegisterClipboardFormatW(w!("PNG")) })
}

/// 剪贴板是否直接提供注册格式 `"PNG"`（无需打开剪贴板）。
pub fn has_png_format() -> bool {
    let fmt = png_format_id();
    fmt != 0 && unsafe { IsClipboardFormatAvailable(fmt).is_ok() }
}

/// 剪贴板是否包含任意受支持的图片格式（`"PNG"` / `CF_DIBV5` / `CF_DIB` / `CF_BITMAP`）。
pub fn has_image() -> bool {
    has_png_format()
        || unsafe {
            IsClipboardFormatAvailable(CF_DIBV5_ID).is_ok()
                || IsClipboardFormatAvailable(CF_DIB_ID).is_ok()
                || IsClipboardFormatAvailable(CF_BITMAP_ID).is_ok()
        }
}

/// 剪贴板是否包含富文本或电子表格格式（用于避免将 Excel / Word 复制文本表格误判为图片）。
pub fn has_rich_text_or_table() -> bool {
    static FMTS: std::sync::OnceLock<[u32; 4]> = std::sync::OnceLock::new();
    let fmts = FMTS.get_or_init(|| unsafe {
        [
            RegisterClipboardFormatW(w!("Rich Text Format")),
            RegisterClipboardFormatW(w!("Csv")),
            RegisterClipboardFormatW(w!("Biff12")),
            RegisterClipboardFormatW(w!("Biff8")),
        ]
    });
    fmts.iter().any(|&f| f != 0 && unsafe { IsClipboardFormatAvailable(f).is_ok() })
}

/// 判断剪贴板是否含非空纯文本（便宜检测，不打开剪贴板）。
pub fn has_text() -> bool {
    unsafe { IsClipboardFormatAvailable(CF_UNICODETEXT.0 as u32).is_ok() }
}

struct ComGuard(bool);

impl ComGuard {
    unsafe fn enter() -> Self {
        let hr = CoInitializeEx(None, COINIT_APARTMENTTHREADED);
        ComGuard(hr == S_OK || hr == S_FALSE)
    }
}

impl Drop for ComGuard {
    fn drop(&mut self) {
        if self.0 {
            unsafe { CoUninitialize() };
        }
    }
}

unsafe fn copy_hglobal(h: HANDLE, max_bytes: usize) -> Option<Vec<u8>> {
    let g = HGLOBAL(h.0);
    let sz = GlobalSize(g);
    if sz == 0 || sz > max_bytes {
        return None;
    }
    let p = GlobalLock(g) as *const u8;
    if p.is_null() {
        return None;
    }
    let out = std::slice::from_raw_parts(p, sz).to_vec();
    let _ = GlobalUnlock(g);
    Some(out)
}

unsafe fn alloc_and_set(fmt: u32, bytes: &[u8]) -> bool {
    let Ok(g) = GlobalAlloc(GMEM_MOVEABLE, bytes.len()) else {
        return false;
    };
    let p = GlobalLock(g) as *mut u8;
    let mut ok = false;
    if !p.is_null() {
        std::ptr::copy_nonoverlapping(bytes.as_ptr(), p, bytes.len());
        let _ = GlobalUnlock(g);
        ok = SetClipboardData(fmt, HANDLE(g.0)).is_ok();
    }
    if !ok {
        let _ = GlobalFree(g);
    }
    ok
}

/// 将剪贴板里的 DIB 数据封装为完整内存 BMP，便于交由 WIC BMP 解码器无损读取。
fn wrap_dib_as_bmp(dib: &[u8]) -> Option<Vec<u8>> {
    if dib.len() < 40 {
        return None;
    }
    let bi_size = u32::from_le_bytes(dib[0..4].try_into().ok()?);
    if bi_size < 40 || bi_size as usize > dib.len() {
        return None;
    }
    let bi_bit_count = u16::from_le_bytes(dib[14..16].try_into().ok()?);
    let bi_compression = u32::from_le_bytes(dib[16..20].try_into().ok()?);
    let bi_clr_used = u32::from_le_bytes(dib[32..36].try_into().ok()?);
    let palette_bytes: u64 = if bi_clr_used > 0 {
        (bi_clr_used as u64) * 4
    } else if bi_bit_count <= 8 {
        (1u64 << bi_bit_count) * 4
    } else {
        0
    };
    // BITMAPINFOHEADER (40B) + BI_BITFIELDS (3) 紧跟 12 字节 RGB 掩码
    let mask_bytes: u64 = if bi_size == 40 && bi_compression == 3 { 12 } else { 0 };
    let off_bits = 14u64.checked_add(bi_size as u64)?.checked_add(mask_bytes)?.checked_add(palette_bytes)?;
    let total_size = 14u64.checked_add(dib.len() as u64)?;
    if off_bits >= total_size || total_size > u32::MAX as u64 {
        return None;
    }
    let mut bmp = Vec::with_capacity(total_size as usize);
    bmp.extend_from_slice(b"BM");
    bmp.extend_from_slice(&(total_size as u32).to_le_bytes());
    bmp.extend_from_slice(&0u32.to_le_bytes());
    bmp.extend_from_slice(&(off_bits as u32).to_le_bytes());
    bmp.extend_from_slice(dib);
    Some(bmp)
}

unsafe fn encode_wic_source_to_png(f: &IWICImagingFactory, src: &IWICBitmapSource) -> Option<Vec<u8>> {
    let out_stream = CreateStreamOnHGlobal(HGLOBAL::default(), true).ok()?;
    let enc = f.CreateEncoder(&GUID_ContainerFormatPng, std::ptr::null()).ok()?;
    enc.Initialize(&out_stream, WICBitmapEncoderNoCache).ok()?;
    let mut frame_enc: Option<IWICBitmapFrameEncode> = None;
    enc.CreateNewFrame(&mut frame_enc, std::ptr::null_mut()).ok()?;
    let frame_enc = frame_enc?;
    frame_enc.Initialize(None).ok()?;
    frame_enc.WriteSource(src, std::ptr::null()).ok()?;
    frame_enc.Commit().ok()?;
    enc.Commit().ok()?;
    let g = GetHGlobalFromStream(&out_stream).ok()?;
    let sz = GlobalSize(g);
    if sz == 0 || sz > CLIP_IMAGE_MAX {
        return None;
    }
    let p = GlobalLock(g) as *const u8;
    if p.is_null() {
        return None;
    }
    let png = std::slice::from_raw_parts(p, sz).to_vec();
    let _ = GlobalUnlock(g);
    is_png(&png).then_some(png)
}

unsafe fn dib_to_png(dib: &[u8]) -> Option<Vec<u8>> {
    let bmp = wrap_dib_as_bmp(dib)?;
    let _com = ComGuard::enter();
    let f: IWICImagingFactory = CoCreateInstance(&CLSID_WICImagingFactory, None, CLSCTX_INPROC_SERVER).ok()?;
    let stream = f.CreateStream().ok()?;
    stream.InitializeFromMemory(&bmp).ok()?;
    let dec = f.CreateDecoderFromStream(&stream, std::ptr::null(), WICDecodeMetadataCacheOnDemand).ok()?;
    let frame = dec.GetFrame(0).ok()?;
    let src: IWICBitmapSource = frame.cast().ok()?;
    encode_wic_source_to_png(&f, &src)
}

unsafe fn hbitmap_to_png(hbmp: HBITMAP) -> Option<Vec<u8>> {
    let _com = ComGuard::enter();
    let f: IWICImagingFactory = CoCreateInstance(&CLSID_WICImagingFactory, None, CLSCTX_INPROC_SERVER).ok()?;
    let bmp = f.CreateBitmapFromHBITMAP(hbmp, HPALETTE::default(), WICBitmapIgnoreAlpha).ok()?;
    let src: IWICBitmapSource = bmp.cast().ok()?;
    encode_wic_source_to_png(&f, &src)
}

/// 将 PNG 解码为兼容传统 Win32 软件的 bottom-up 32bpp `CF_DIB` 字节块。
unsafe fn png_to_dib(png: &[u8]) -> Option<Vec<u8>> {
    let _com = ComGuard::enter();
    let f: IWICImagingFactory = CoCreateInstance(&CLSID_WICImagingFactory, None, CLSCTX_INPROC_SERVER).ok()?;
    let stream = f.CreateStream().ok()?;
    stream.InitializeFromMemory(png).ok()?;
    let dec = f.CreateDecoderFromStream(&stream, std::ptr::null(), WICDecodeMetadataCacheOnDemand).ok()?;
    let frame = dec.GetFrame(0).ok()?;
    let (mut w, mut h) = (0u32, 0u32);
    frame.GetSize(&mut w, &mut h).ok()?;
    if w == 0 || h == 0 {
        return None;
    }
    let pixel_bytes = (w as u64).checked_mul(h as u64)?.checked_mul(4)?;
    if pixel_bytes > MAX_DECODED_BYTES {
        return None;
    }
    let src: IWICBitmapSource = frame.cast().ok()?;
    let conv = f.CreateFormatConverter().ok()?;
    conv.Initialize(
        &src,
        &GUID_WICPixelFormat32bppBGRA,
        WICBitmapDitherTypeNone,
        None,
        0.0,
        WICBitmapPaletteTypeCustom,
    )
    .ok()?;
    let stride = (w as usize) * 4;
    let mut top_down = vec![0u8; pixel_bytes as usize];
    conv.CopyPixels(std::ptr::null(), stride as u32, &mut top_down).ok()?;

    let hdr = BITMAPINFOHEADER {
        biSize: std::mem::size_of::<BITMAPINFOHEADER>() as u32,
        biWidth: w as i32,
        biHeight: h as i32, // 正值 = bottom-up，兼容所有 Win32 程序
        biPlanes: 1,
        biBitCount: 32,
        biCompression: BI_RGB.0,
        biSizeImage: pixel_bytes as u32,
        ..Default::default()
    };
    let hdr_bytes = std::slice::from_raw_parts(&hdr as *const BITMAPINFOHEADER as *const u8, std::mem::size_of::<BITMAPINFOHEADER>());
    let mut dib = Vec::with_capacity(hdr_bytes.len() + top_down.len());
    dib.extend_from_slice(hdr_bytes);
    for row in (0..h as usize).rev() {
        let start = row * stride;
        dib.extend_from_slice(&top_down[start..start + stride]);
    }
    Some(dib)
}

/// 读取剪贴板图片并返回 PNG 字节（优先直取 `"PNG"` 格式，其次转码 `CF_DIBV5` / `CF_DIB` / `CF_BITMAP`）。
pub fn get_image_png(hwnd: HWND) -> Option<Vec<u8>> {
    if !has_image() {
        return None;
    }
    unsafe {
        if !open(hwnd) {
            return None;
        }
        let png_fmt = png_format_id();
        let mut direct_png = None;
        let mut raw_dib = None;
        let mut bitmap_png = None;

        if png_fmt != 0 && IsClipboardFormatAvailable(png_fmt).is_ok() {
            if let Ok(h) = GetClipboardData(png_fmt) {
                if let Some(bytes) = copy_hglobal(h, CLIP_IMAGE_MAX) {
                    if is_png(&bytes) {
                        direct_png = Some(bytes);
                    }
                }
            }
        }
        if direct_png.is_none() {
            for fmt in [CF_DIBV5_ID, CF_DIB_ID] {
                if IsClipboardFormatAvailable(fmt).is_ok() {
                    if let Ok(h) = GetClipboardData(fmt) {
                        if let Some(bytes) = copy_hglobal(h, MAX_DECODED_BYTES as usize) {
                            raw_dib = Some(bytes);
                            break;
                        }
                    }
                }
            }
        }
        if direct_png.is_none() && raw_dib.is_none() && IsClipboardFormatAvailable(CF_BITMAP_ID).is_ok() {
            if let Ok(h) = GetClipboardData(CF_BITMAP_ID) {
                // HBITMAP 句柄仅在 CloseClipboard 之前有效，需在关闭前完成编码。
                bitmap_png = hbitmap_to_png(HBITMAP(h.0));
            }
        }
        let _ = CloseClipboard();

        if let Some(png) = direct_png {
            return Some(png);
        }
        if let Some(dib) = raw_dib {
            return dib_to_png(&dib);
        }
        bitmap_png
    }
}

/// 将 PNG 图片同时以 `"PNG"` 与 `CF_DIB` 写入系统剪贴板，返回写入后的序列号用于防回环。
pub fn set_image_png(hwnd: HWND, png: &[u8]) -> Option<u32> {
    if png.is_empty() || png.len() > CLIP_IMAGE_MAX || !is_png(png) {
        return None;
    }
    unsafe {
        // 先在锁外解码出 CF_DIB，缩短剪贴板锁定时间。
        let dib = png_to_dib(png);
        if !open(hwnd) {
            return None;
        }
        let _ = EmptyClipboard();
        let mut ok = false;
        let png_fmt = png_format_id();
        if png_fmt != 0 {
            ok |= alloc_and_set(png_fmt, png);
        }
        if let Some(ref dib_bytes) = dib {
            ok |= alloc_and_set(CF_DIB_ID, dib_bytes);
        }
        let _ = CloseClipboard();
        ok.then(|| GetClipboardSequenceNumber())
    }
}

pub fn sequence() -> u32 {
    unsafe { GetClipboardSequenceNumber() }
}

pub fn listen(hwnd: HWND, on: bool) {
    unsafe {
        let _ = if on { AddClipboardFormatListener(hwnd) } else { RemoveClipboardFormatListener(hwnd) };
    }
}
