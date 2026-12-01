# GPGPU-LogFileSearch

A lightweight, zero-dependency **OpenGL 4.3 Compute Shader** log scanner for Delphi to search millions of log lines in milliseconds. I built this just to test headless GPU speeds on massive datasets — feel free to have fun with it!
   
**Just 486 lines of code(includes shader) and that's it.**   
So you see, it's really no big thing in code... but a huge difference in time (& Energy).   
            
[![Ask DeepWiki](https://deepwiki.com/badge.svg)](https://deepwiki.com/LaMitaOne/GPGPU-LogFileSearch)    

<img height="400" alt="Unbenannt" src="https://github.com/user-attachments/assets/b2b8501a-4b06-4f2b-9975-7c554152a75f" />
  
## Benchmark (2,000,000 Lines / 192.9 MB — Ryzen 5 4500U Integrated Vega 6)

| Method | Matches | Duration | Speedup |
| :--- | :---: | :---: | :---: |
| **Classic CPU Loop (`ContainsText` scan)** | 199,136 | 1,005.48 ms | 1× |
| **GPU Compute Shader (`uGPULogFilter`)** | 199,136 | **12.35 ms** | **~81× faster** |

## Features

- **Zero External Dependencies:** Pure Delphi (`Winapi.OpenGLext`) — no CUDA, OpenCL, or external DLLs.
- **Headless 1×1 OpenGL 4.3 Context:** Runs cleanly in VCL, FMX, or console apps.
- **64-Byte `std430` Log Struct:** Packs line numbers, log levels, timestamps, and ASCII payload into VRAM.
- **Parallel Atomic Match Collection:** 256-thread workgroups using `atomicCounterIncrement`.
- **Built-in 2M-Line Generator & Benchmark:** Includes tools to test out of the box or with custom `.log` / `.txt` files.

## Quick Start

```pascal
// 1. Initialize headless OpenGL 4.3 context
FGPUFilter := TLogGPUFilter.Create(3000000);

// 2. Load log file or generate synthetic lines
FGPUFilter.LoadFromFile('server.log', LoadMS, BytesRead);

// 3. Query in real time
Hits := FGPUFilter.Filter('timeout', LOG_LVL_ALL, 0, 86399, TotalMatches, GpuMS);
```

## Requirements & License

- **Delphi** with standard RTL + `Winapi.OpenGLext`.
- Windows GPU/driver supporting **OpenGL 4.3+** (NVIDIA, AMD, or Intel integrated).
- Released under the **MIT License**.


  DataSet Filter GPU Compute Shader Sample https://github.com/LaMitaOne/GPGPU-DataSetFilter   
