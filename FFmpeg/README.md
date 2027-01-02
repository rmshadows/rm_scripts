# FFmpeg辅助工具

# 文件列表

## FFmpegConvertVFR.sh

处理可变帧率视频

`ffmpeg -y -vaapi_device /dev/dri/renderD128 -i "1.MP4" -vf "fps=30,format=nv12,hwupload" -fps_mode cfr -c:v hevc_vaapi -qp 28 -c:a aac -b:a 128k "1_EDIT_30fps_CFR_HEVC.mp4"`

## FfmpegCut.sh

裁剪视频、音频文件

原理：`ffmpeg -ss 00:00:00 -to 00:01:00 -i input.mp4 -vcodec copy -acodec copy output.mp4`

## FFmpegFilesTxt.py

生成`ffmpeg -f concat -i file_list.txt -c copy OUT.MP4`合并视频、音频需要的文件列表。如：

```
file '1.MP4'
file '2.MP4'
file '3.MP4'
```

## RandomMusic.py

根据所给文件夹，生成随机音乐列表(**请保证文件夹中的音乐文件格式统一**！！)

## FFmpegMergeVideosAndAudio.sh

将视频和音频合并成成品视频。音频不够长时循环，成品长度默认等于视频时长。当前文件夹刚好 1 个视频 + 1 个音频时，直接运行即可。文件不唯一时再指定：`./FFmpegMergeVideosAndAudio.sh 视频.mp4 音频.mp3`。需要固定长度时再手写时长。

## GenerateCover

生成视频封面

## FFmpegAppendSRT

添加字幕

## FfmpegBitrate

修改码率

## FFmpegConcat

合并当前文件夹内同一扩展名的全部文件，不进入子目录。省略参数时，自动识别当前文件夹里成组的视频扩展名，例如 `.MP4` `.mp4` `.AVI` `.MOV`。只有一种扩展名成组时，按文件名自然排序直接合并。多种扩展名都各自成组时，再指定：`./FFmpegConcat.sh mp4`。编码、分辨率、音频采样率需要一致。

## FFmpegAudioSampleRate

修改视频的音频采样率

## ConcatMTS

合并当前文件夹中所有的MTS文件

## m3u8_to_mp4

此脚本用于批量将当前目录下所有 .m3u8 格式的视频播放列表文件转换成 .mp4 视频文件。

## MP42MTS

当前文件夹中所有MP4扩展名的文件转为MTS

## MTS2MP4

当前文件夹中所有MTS扩展名的文件转为MP4

## vfr_to_edit_gpu.sh

使用GPU将可变帧率视频转化成Prores等视频（视频体积会很大）

## vfr_to_edit.sh

可变帧率视频转化成Prores等视频（视频体积会很大）

# 我的视频处理流程

1. `FfmpegCut.sh`裁剪视频(裁剪去不需要的内容)
2. `FFmpegFilesTxt.py`生成合并视频需要的文件(合并分块视频)，然后用脚本最后给的命令合并
3. `RandomMusic.py`合并音频(生成随机音乐文件)
4. `FFmpegMergeVideosAndAudio.sh`合并音频和视频(视频的原有音频会被替换)

# 进度条

会真正跑 ffmpeg 的工具都会显示进度条，包括合并、裁剪、音视频合并、转码、字幕、m3u8 转换。进度按已处理时长计算。

# 更新日志

- 20270102——0.0.7
  - concat 可自动识别当前文件夹里成组的视频扩展名并按顺序合并
  - 音视频合并可自动识别刚好 1 个视频 + 1 个音频，时长跟视频走

- 20270102——0.0.6
  - 合并、裁剪、音视频合并和其他 ffmpeg 工具加上进度条

- 20251213——0.0.5
  - 增加了VFR处理

- 20230719——0.0.4
  - 新增音频采样率工具

- 20230111——0.0.3
  - 新增码率工具

- 20221107——0.0.2
  - 新增封面工具
- 20220902——0.0.1
  - 初版















