# GPGPU-StringList
A zero-dependency, 100% drop-in replacement for Delphi's `TStringList` (`TGPUStringList = class(TStringList)`) that accelerates `IndexOf`, `IndexOfName`, `ContainsSubStr`, and full-text substring searches (`FindAll`) using a headless OpenGL 4.3 Compute Shader (SSBO).
