# 第三方组件与模型

AlwaysDive 的自有代码使用 [MIT 许可证](LICENSE)。以下清单说明 0.1.14 的依赖边界。各组件的许可证和服务条款分别适用。

## 安装包内容

Swift 主程序及命令行工具使用 macOS 系统框架，SwiftPM 没有外部包依赖。安装包还包含项目自己的 Python 识别服务源码、依赖声明和锁文件。它不附带 Python 解释器、第三方 Python 包、模型权重、Ollama、Skydive 或任何账户凭据。

## 可选的本地语音识别

选择本地识别后，[uv](https://github.com/astral-sh/uv) 按 `runtime/local-asr/pyproject.toml` 与 `uv.lock` 安装所需依赖。下表列的是直接依赖。版本、传递依赖及二进制包中的其他组件请核对锁文件和相应发行物中的许可声明。

| 组件 | 上游许可 |
| --- | --- |
| [FastAPI](https://pypi.org/project/fastapi/)、[truststore](https://pypi.org/project/truststore/) | MIT |
| [Uvicorn](https://pypi.org/project/uvicorn/) | BSD-3-Clause |
| [python-multipart](https://pypi.org/project/python-multipart/)、[sherpa-onnx](https://github.com/k2-fsa/sherpa-onnx/blob/master/LICENSE)、[huggingface-hub](https://pypi.org/project/huggingface-hub/) | Apache-2.0 |
| [NumPy](https://pypi.org/project/numpy/) | 主体 BSD-3-Clause，另含其他许可组件，见具体发行包 |
| [certifi](https://pypi.org/project/certifi/) | MPL-2.0 |
| [MLX Audio](https://pypi.org/project/mlx-audio/)、[faster-whisper](https://pypi.org/project/faster-whisper/) | MIT |

## 模型与外部服务

模型文件由使用者按需下载。代码库的许可不授予模型权重的使用或再分发权。请按所选模型及其转换版本的模型卡核对许可。

- 本地语音模型来源见 `runtime/local-asr/alwaysdive_asr/models.py`，包括 [sherpa-onnx 模型发布页](https://github.com/k2-fsa/sherpa-onnx/releases/tag/asr-models) 与 [MLX Community](https://huggingface.co/mlx-community)。
- 本地判断可连接独立安装的 [Ollama](https://github.com/ollama/ollama)。[模型库](https://ollama.com/library)中各模型另有许可。
- 云端转写、判断和 Skydive 由各自提供方运营。服务可用性、数据处理和费用遵循相应条款。商标与产品名称归各自所有者所有。
