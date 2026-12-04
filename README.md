# GPGPU-StringList (`TGPUStringList`)

A **zero-dependency, 100% drop-in replacement for Delphi's `TStringList`** (`TGPUStringList = class(TStringList)`) that accelerates `IndexOf`, `IndexOfName`, `ContainsSubStr`, and full-text substring searches (`FindAll`) using a headless **OpenGL 4.3 Compute Shader (SSBO)**.
      
[![Ask DeepWiki](https://deepwiki.com/badge.svg)](https://deepwiki.com/LaMitaOne/GPGPU-StringList)    
    
<img width="978" height="652" alt="Unbenannt" src="https://github.com/user-attachments/assets/e10fe7a2-c105-40ff-aec8-b40be2dc0a5c" />
    
         
> 💡 **Inspired by [Mauro Botta](https://github.com/maurobotta)** — built around the idea of an *"Attach-on-Command"* GPU-accelerated `TStringList` drop-in that speeds up existing Delphi codebases with **zero manual `Attach()` calls** and **zero refactoring**.

---

## ✨ Key Features

- **100% Drop-In `TStringList` Replacement:** Inherits directly from `System.Classes.TStringList`. Works with `.Add()`, `.AddStrings()`, `.LoadFromFile()`, `.Insert()`, `.Delete()`, `.Clear()`, `.BeginUpdate()` / `.EndUpdate()`, `.CaseSensitive`, `.IndexOf()`, and `.IndexOfName()`.
- **Automatic "Attach-on-Command" (Lazy GPU Sync):** No manual `Attach()` method needed! Any modification automatically marks the internal GPU buffer dirty; the first query (`IndexOf`, `IndexOfName`, `FindAll`, `ContainsSubStr`) uploads the string pool to VRAM once, and every subsequent query runs directly in VRAM in **~3.5 ms**.
- **Smart CPU Threshold (`GPUThreshold = 4096`):** Lists smaller than `GPUThreshold` automatically use standard `inherited IndexOf()` with zero GPU upload overhead.
- **Deterministic First-Match `IndexOf`:** Uses GLSL `atomicMin` on the result index SSBO so `IndexOf(S)` is guaranteed to return the exact lowest (first) matching index — 100% identical to `TStringList.IndexOf(S)`.
- **Arbitrary String & Query Lengths:** Strings are packed into a contiguous 4-byte-aligned character SSBO paired with an `(offset, length)` descriptor SSBO, and search queries are uploaded via a dedicated query SSBO (no fixed 16- or 48-character truncation!).
- **Zero External Dependencies:** Pure Delphi RTL (`Winapi.Windows`, `Winapi.OpenGL`, `Winapi.OpenGLext`, `System.Classes`, `System.SysUtils`) — no VCL/FMX coupling in `uGPUStringList.pas`, no external DLLs, and no runtime shader compiler required.
- **Full UTF-8 & Unicode Support:** Encodes strings and search queries as UTF-8 bytes directly inside the SSBO — supporting German umlauts (`ä, ö, ü, ß`), currency symbols (`€`), accents, Cyrillic, Asian scripts, and emojis with both case-sensitive and case-insensitive matching (`108×` faster substring search on UTF-8 text).
      
---

## ⚡ Real-World Benchmark (1,000,000 Strings)

Tested on **AMD Ryzen 5 4500U (integrated Radeon Vega 6 iGPU, 6 CUs, shared DDR4 RAM)** with `1,000,000` string entries (`~44 MB` raw text):

| Operation | `TStringList` (CPU) | `TGPUStringList` (GPU Warm VRAM) | Speedup |
| :--- | :---: | :---: | :---: |
| **`IndexOf` (exact match at index `500,000`)** | `46.02 ms` | **`3.47 ms`** | **13.25× faster** |
| **`FindAll` (full-text substring scan across 1M lines)** | `97.47 ms` | **`3.61 ms`** | **26.97× faster** |

*(Note: On dedicated GPUs like NVIDIA RTX or AMD Radeon RX with GDDR6 VRAM, warm queries typically drop below **0.5 ms**.)*

---

## 🚀 Quick Start

Simply replace `TStringList` with `TGPUStringList` — everything else in your existing code stays identical:

```pascal
uses
  System.SysUtils, uGPUStringList;

var
  List: TGPUStringList;
  Idx: Integer;
  Matches: TArray<Integer>;
begin
  List := TGPUStringList.Create;
  try
    List.BeginUpdate;
    try
      List.LoadFromFile('large_data.txt'); // or List.Add(...) in a loop
    finally
      List.EndUpdate;
    end;

    // 1st query triggers automatic lazy VRAM sync ("Attach-on-Command")
    Idx := List.IndexOf('Customer record #500000 - product SKU-500000');

    // Subsequent queries hit VRAM directly (~3.5 ms on an iGPU!)
    List.CaseSensitive := False;
    Matches := List.FindAll('SKU-500000');

    if List.ContainsSubStr('ERROR_CRITICAL') then
      Writeln('Critical entry found!');
  finally
    List.Free;
  end;
end;
```

---

## 📁 Repository Structure

- **`uGPUStringList.pas`** — Standalone, framework-independent `TGPUStringList` unit (works in VCL, FireMonkey, Console, Windows Services, and WebBroker/DataSnap servers).
- **`Demo_FMX/`** — Ready-to-compile FireMonkey benchmark application comparing `TStringList` vs. `TGPUStringList` on 1,000,000 entries with live result verification.

---
    
## Changelog    
    
### v1.1.0     
- **Full UTF-8 / Unicode Support:** Replaced ASCII truncation with lossless UTF-8 encoding (`äöüß`, `€`, accents, Cyrillic, emojis) for both case-sensitive and case-insensitive (`AnsiUpperCase`) GPU searches.     
- **Deterministic `FindAll` Order:** Sorted returned hit indices in ascending order to match standard CPU loop behavior.    
- **1 GB SSBO Safety Guard:** Added automatic CPU fallback when total UTF-8 buffer size exceeds 1 GB.    
       

## 🔗 Related GPGPU Delphi Projects

- **[GPGPU-DataSetFilter](https://github.com/LaMitaOne/GPGPU-DataSetFilter)** — 169× faster in-memory `TDataSet` / `TFDMemTable` filtering via GPU Compute Shaders.
- **[GPGPU-LogFileSearch](https://github.com/LaMitaOne/GPGPU-LogFileSearch)** — Multi-million-line log file substring search on the GPU.
- **[Yutani-GPUInfo](https://github.com/LaMitaOne/Yutani-GPUInfo)** — Zero-dependency hardware & OpenGL/Vulkan capability detector for Delphi.

---

## 📜 License

MIT License — free to use in open-source and commercial Delphi projects.
