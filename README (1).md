# OASM 8086 汇编器 —— C# 移植版

把 **Seattle Computer Products 8086 Assembler version 2.44**（Tim Paterson 为 86-DOS/MS-DOS 写的
`ASM.COM` 前身）按原程序逻辑实现为 C#，与同目录的 C 版逻辑一一对应，输出逐字节相同。

## 文件

| 文件 | 内容 |
|---|---|
| `Assembler.cs` | 核心：两遍扫描、词法、表达式、操作数、指令编码组、中间码、HEX/PRN/COM 输出 |
| `OpTables.cs` | 8086 指令表（44 组 / 149 项）+ 8087 表（18 组 / 89 项），与原 `OPTAB` / `NDPTAB` 逐条对应 |
| `Program.cs` | 命令行入口 |
| `oasm.csproj` | .NET SDK 工程文件（VS 直接打开即可） |

## 编译

```bash
# 方式 1：.NET SDK
dotnet build -c Release
dotnet run -- test1.asm

# 方式 2：Mono
mcs -out:oasm.exe OpTables.cs Assembler.cs Program.cs
mono oasm.exe test1.asm
```

Visual Studio：直接"打开项目"选 `oasm.csproj` 即可（目标框架默认 net8.0，可在 csproj 里改成
net6.0 / net48）。源文件均保存为 **UTF-8 with BOM**，避免中文注释在 936 代码页下乱码。

## 用法

```
oasm [-c] [-h] [-x] [-l] [-s] file.asm

  -c   输出 .COM（裸二进制，默认）
  -h   额外输出 .HEX（Intel HEX）
  -x   不输出 .COM（与 -h 搭配即只出 HEX）
  -l   不生成 .PRN 清单
  -s   输出符号表
```

## 与 C 版的对应

| C 版 | C# 版 | 说明 |
|---|---|---|
| 全局静态变量 | `Assembler` 字段 | 逐个对应（`pc` / `oldpc` / `addr_` / `dlabel_` …） |
| `longjmp(line_jmp)` | `throw new AsmException(code)` | 出错跳到行末，由 `Pass1` 的 try/catch 接住 |
| `uint8_t` / `uint16_t` | `int` / `ushort` | 字节运算统一用 int，写入数组时转换 |
| `static const OpEntry[]` + `ES()` 宏 | `new OpGroup(new OpEntry(...))` | 表内容由脚本从 C 版转换，保证一致 |
| `FILE*` | `FileStream` | 逐字节写，保持 `\r\n` 与原始字节不变 |
| 函数指针数组 `OPTAB` | `OpGroup[][]` | 处理函数是实例方法组 `Grp7` 等 |

## 验证

与 C 版做了逐字节对比（同一批测试源）：

```
test1  COM=OK PRN=OK      test2  COM=OK PRN=OK      test3  COM=OK PRN=OK
t6     COM=OK PRN=OK      t7     COM=OK PRN=OK
test1.HEX / test2.HEX 与 C 版 -h 输出完全一致
```

用 C# 版汇编原 `OASM.ASM`（4004 行）自身：0 错误，与 C 版结果相同。

生成的 `test1.COM`（32 字节，加载地址 0x100）：

```
8B C3 A3 00 01 C6 06 00 02 05 05 05 00 B9 34 12
01 0E 00 03 40 D1 E0 E9 E6 FF C3 48 49 00 34 12
```
