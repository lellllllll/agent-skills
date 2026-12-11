---
name: python-via-uv
description: 运行 Python 代码、执行 Python 测试或工具、准备 Python 解释器或依赖时使用。通过 uv 执行，同时遵循当前项目原有的版本、锁文件和环境约定。
---

# 通过 uv 使用 Python

凡由 Agent 发起的 Python 执行、解释器准备和依赖安装，都以 `uv` 为入口。其他技能或 README 里出现的 `python`、`py`、`pip`、`pytest` 等命令，也按下面的规则运行；若某个已安装技能的本地覆写明确指定了专用虚拟环境或调用方式，优先遵循该覆写约定。用户要求开发或修改的 Python 程序沿用项目原有的启动方式和发布约定。

## 先确定环境归属

查看目标脚本或包所属目录的 README、依赖清单、锁文件和工作区成员关系。已有 `uv.lock`、属于明确的 uv workspace，或项目文档明确指定 uv，才采用该项目的 uv 流程。单独的 `pyproject.toml`、`.venv` 或 `.python-version` 均不足以认定为 uv 项目。工具和业务项目分别判断归属，例如从业务目录调用已安装的技能时，应使用该技能自己的环境。

## 选择运行方式

- **已有 uv 项目**。从项目约定的根目录运行 `uv run --locked python -m pytest` 等命令，沿用原有 Python 版本、依赖组和 extras。若需保留现场环境且它已准备好，用 `uv lock --check` 核对锁，再用 `uv run --no-sync` 执行。锁缺失或过期时，保留现场并说明差异。只有任务明确涵盖依赖变更时才生成或更新锁。
- **非 uv 项目已有可用环境**。用 `uv run --no-project --python "<既有虚拟环境的 Python 绝对路径>" python -m pytest` 选择目标环境，使解释器和通过 `PATH` 查找的工具来自同一环境。原流程依赖激活脚本、原生库或环境变量时，保留其启动上下文，例如 `uv run --no-project -- conda run -p "<已有环境路径>" python -m pytest`。
- **普通脚本或只有 requirements 的项目**。使用仓库外的 uv 临时环境。纯标准库可用 `uv run --no-project --isolated --managed-python python -B script.py`。普通依赖清单可在 `python` 前加 `--with-requirements requirements.txt`。沿用项目指定的 Python 版本、约束和包源。仅供本次任务使用的附加包用 `--with`。
- **带哈希的依赖清单**。如果清单或其引用文件含 `--hash`，或原安装流程要求 `--require-hashes`，使用 `uv venv --no-project --managed-python --python <项目版本> "<仓库外的新环境目录>"` 创建空环境。从项目原来的工作目录执行 `uv pip install --python "<新环境的 Python>" --require-hashes -r requirements.txt`，沿用项目的约束和包源。安装成功后用 `uv run --no-project --python "<新环境的 Python>" python -B script.py` 执行。校验失败即停止并报告。
- **带 PEP 723 元数据的独立脚本**。若脚本旁已有 `script.py.lock`，使用 `uv run --no-project --locked --script script.py`。锁与声明不一致时，报告差异并保留原锁。若没有脚本锁且项目允许无锁运行，使用 `uv run --no-project --script script.py`。
- **Poetry、Pipenv、Conda 等有专用锁或环境定义的项目**。优先使用上面的既有环境。需要重建时，用原工具按原定义在仓库外恢复，再经 uv 调用。保留锁定版本、哈希、依赖组、平台约束及私有源。当前工具无法忠实还原时，指出具体缺项，避免猜包名或重新解析一套版本。

## 允许写入的位置

非 uv 项目的运行环境、临时依赖和缓存放在用户目录或系统临时目录。运行或测试本身不授权执行 `uv init/add/lock/sync/python pin` 来改造项目，也不授权创建项目内 `.venv`、`uv.lock`、`uv.toml`、`.python-version` 或改写 `pyproject.toml`、原依赖清单、CI 和启动脚本。安装依赖时使用显式目标环境，避免裸 `pip`、`--system` 和意外复用当前激活环境。

遇到 `-e .`、本地构建后端或会生成缓存的测试，按任务的写入边界选择仓库外副本、`python -B` 或测试工具的缓存参数。只在用户明确要求迁移、初始化或变更依赖时，按授权范围修改相应文件。若 shell 找不到 `uv`，先定位已有的用户级可执行文件；确实缺失时按任务授权准备 uv，或报告缺项。
