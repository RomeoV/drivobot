module LuxorExtFFMPEG

# GIFs and movies from `animate()`, loaded with `using FFMPEG`.
using Luxor, FFMPEG

Luxor._ffmpeg(cmd::Cmd) = FFMPEG.exe(cmd)

end
