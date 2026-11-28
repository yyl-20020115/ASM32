# OASM 8086 汇编器 —— C 语言移植版

把 **Seattle Computer Products 8086 Assembler version 2.44**（`uploads/OASM.ASM`，4004 行 8086 汇编，
即 MS-DOS `ASM.COM` 的前身，Tim Paterson 1983 年最后一版）按原程序逻辑改写为可编译、可运行的 C 程序。

- 源码：`oasm.c`（单文件，约 2500 行，UTF-8 with BOM）
- 构建：
  - GCC / Clang：`gcc -O2 -std=c99 -o oasm oasm.c`
  - Visual Studio：直接加入工程编译，或生成后用 `cl /W3 oasm.c`
- 运行：`oasm test1.asm` → 生成 `test1.COM`（裸二进制）与 `test1.PRN`（清单）；加 `-h` 另出 `.HEX`

### 关于 Visual Studio（重要）

源文件带中文注释，**必须保存为 UTF-8 with BOM**（当前文件已经带 BOM）。
MSVC 在无 BOM 时按本地代码页（简体中文系统是 936/GBK）解析，中文的 UTF-8 字节会与后面的
ASCII 字母拼成 GBK 双字节字符，把字母"吃掉"，于是出现：

```
warning C4819: 该文件包含不能在当前代码页(936)中表示的字符
error C2065: "iy": 未声明的标识符
error C2065: "g_exprmode": 未声明的标识符
warning C4013: "lookup"未定义
error C2059: 语法错误:"if"
```

这些都是编码引起的连锁错误，不是代码本身的问题。三种处理方式任选其一：

1. 保持文件为 **UTF-8 with BOM**（推荐，当前状态）；
2. VS 项目属性 → C/C++ → 命令行 追加 `/utf-8`；
3. 用 VS 的"文件 → 高级保存选项"另存为 UTF-8 带签名（或 GBK）。

另外文件开头已有 `#define _CRT_SECURE_NO_WARNINGS`，用于屏蔽 `fopen/sprintf/strncat`
的 C4996 安全警告。

## 1. 保留的原程序设计

移植不是"重新写一个汇编器"，而是**逐段对应**原汇编的结构：

| 原程序 | C 实现 | 说明 |
|---|---|---|
| `LOOP` / `ASMLIN` / `NEXLIN` | `pass1()` / `asmlin()` / `nexlin()` | 第一遍：逐行扫描，生成中间码 |
| `NEXTCHR` | `nextchr()` | 源码字符流（EOF = 0x1A） |
| `GETSYM` / `GETSY` / `READID` / `REGCHK` / `FPREG` | `getsym()` / `readid()` / `regchk()` / `fpreg()` | 词法：标识符、数字、寄存器、B/W/S/L/T 尺寸标志、ST(n) |
| `GETVAL` / `EXPRESSION` / `TERM` / `FACTOR` / `STRING` | `getval()` / `expression()` / `term()` / `factor()` / `factor_string()` | 表达式：`+ - * / ( )`、`$`、'字符串'、基址/变址识别 |
| `GETLAB` / `LOOKUP` / `LOOK` / `CREATE` | `getlab()` / `lookup()` / `sym_create()` | 标签与二叉排序符号树（原为"从高地址向下生长"的堆，C 里改为节点数组） |
| `GETOP` / `GETOP1` / `GETOP2` / `MROPS` | 同名函数 | 操作数解析与双操作数通用编码 |
| `GRP1..GRP23` / `ALIGN` / `END` / `ENDIF` | `grp1()..grp23()` / `do_align()` / `do_end()` / `do_endif()` | 每条指令的编码语义 |
| `PUT` / `GEN` / `GEN1` / `PUTCD` / `PUTINC` | `putb()` / `gen()` / `gen1()` / `putcd()` / `putinc()` | 中间码生成 |
| `PUTWOR` / `PUTBYT` / `PUTADD` / `PUTCHK` | `putwor()` / `putbyt()` / `putadd()` / `putchk2()` | 立即数与位移（含前向引用占位） |
| 第二遍 `FIXLINE` / `NEXBT` / `FIXUP` / `EMARK` / `SPCFUN` | `pass2()` | 解释中间码，回填前向引用，输出目标码 |
| `SAVCD` / `OUTLIN` / `REPERR` / `CODBYT` / `ENHEXL` | 同名函数 | 清单与 HEX 记录 |
| `FINI` / `NODE` | `finish()` / `dump_node()` | 统计信息、符号表 dump |
| `OPTAB`（26×5）/ `NDPTAB` | `optab[][]` / `ndptab[]` | 8086 / 8087 助记符表（表内容逐条照抄） |
| `FORMATTAB` | `formattab[]` | 8087 内存操作数格式表 |

### 中间码格式（原程序的核心设计）

第一遍不直接产生目标码，而是产生"代码字节 + 定位标志"混合流：

```
[标志字节][最多 4 个代码字节][标志字节][最多 4 个代码字节] ...
```

标志字节每 2 位描述一个字节：

| 位对 | 含义 |
|---|---|
| `00` | 纯代码 |
| `01` | 字节回填：后随 2 字节符号指针 + 2 字节常量，占 1 个标志位但 4 个字节 |
| `10` | 字回填：同上，输出 2 字节 |
| `11` | 行结束/特殊项：后随 1 字节（错误码，或 F7..FF 的 ORG/PUT/DS 功能码 + 2 字节数据） |

第二遍 `pass2()` 顺序解释这条流：遇到回填就去符号树取值（第一遍未定义的标签此时已定义），
遇到行结束就输出一行清单并处理 ORG/PUT/DS 引起的地址跳变。

## 2. 用法

```
oasm [-c] [-h] [-x] [-l] [-s] file.asm

  -c   输出 .COM（裸二进制，默认）
  -h   额外输出 .HEX（Intel HEX）
  -x   不输出 .COM（与 -h 搭配即"只出 HEX"）
  -l   不生成 .PRN 清单
  -s   结束时输出符号表
```

生成文件与源文件同名：

| 文件 | 何时生成 | 内容 |
|---|---|---|
| `xxx.COM` | 默认（`-x` 可关闭） | 裸二进制，从 0x100 开始，供 DOS 直接加载 |
| `xxx.HEX` | 仅 `-h` | Intel HEX 记录（保留原程序格式） |
| `xxx.PRN` | 默认（`-l` 可关闭） | 汇编清单，含地址、目标码、源码与错误信息 |

### .COM 的生成方式

第二遍输出每个目标字节时，除了写清单/HEX，还会把它按**输出地址**（`HEXADD`，即 `ORG`/`PUT` 设置的值）
存进 64 KB 镜像 `combuf[]`；结束时一次性写成文件：

- 起始地址 ≥ 0x100 时，文件从 **0x100** 开始写（低地址空洞补 0），符合 COM 加载约定；
- `ORG`/`PUT` 造成地址跳跃时，中间空洞自动补 0；
- 输出地址由 `PUT` 决定（未写 `PUT` 时默认 0x100）；只有 `PUT` 到低于 0x100 的地址才会从更低处开始写
  （非标准 COM，由用户自行负责）。

例：`oasm test1.asm` → `test1.COM`（32 字节）+ `test1.PRN`；
`oasm -h test1.asm` → 同时再生成 `test1.HEX`。

## 3. 与原程序的差异

| 项目 | 原程序 | C 版 |
|---|---|---|
| 文件 I/O | FCB + `INT 33`（86-DOS 系统调用） | 标准 C `FILE*`，命令行参数 |
| 内存布局 | 代码区向上、符号堆向下，中间码直接在内存 | 静态数组 `codebuf[]`（1 MB）+ 符号节点数组 |
| 行结束 | 只认 CR LF | 读入时把 LF/CR 统一规范化为 CR LF |
| 符号比较 | "末字符高位置 1"的位技巧 | 显式长度 + `memcmp`（等价） |
| `RET` 作为操作数 | `LSTRET` + `RETPT` 链 | 同样实现：近距离直接用常量，远距离挂回填记录 |
| 中断/退出 | `INT 32` | `exit()` |
| 输出文件 | 只有 .HEX 与 .PRN | 默认 .COM（裸二进制），`-h` 时另出 .HEX，.PRN 保持 |
| 8087 内存格式 | `FORMATTAB` 位压缩表 | 原样保留（同样的位运算，含原有行为） |

## 4. 支持的语法（与原汇编器一致）

- 指令：8086 全部常用指令 + 8087 浮点指令（`FLD/FADD/FSTP/FADDP...`，按原表支持范围）
- 伪指令：`DB` `DW` `DM` `DS` `ORG` `EQU` `PUT` `ALIGN` `IF` `ENDIF` `END`
- 尺寸标志：`B` `W` `S` `L` `T`（如 `MOV B,[200H],5`、`FLD L,[300H]`）
- 表达式：`+ - * / ( )`、`$`（当前行地址）、十六进制 `1234H`、十进制、`''` 转义引号
- 注释：`;`，标签必须顶格，指令需缩进（SCP 汇编器的传统约定）

## 5. 测试

| 测试 | 覆盖点 | 结果 |
|---|---|---|
| `test1.asm` | 基本指令、立即数、`A0-A3` 累加器优化、短跳转、`DB/DW` | 全对，0 错 |
| `test2.asm` | 前向引用回填、`DM` 字符串、`IF/ENDIF` 嵌套、8087、`EQU` | 全对，0 错 |
| `test3.asm` | 各种寻址方式、`$`、表达式、`RET L`、`RET n`、字符常量 | 全对 |
| `t6.asm` | `ORG`/`PUT` 造成的 HEX 记录分段 | 正确分两条记录 |
| `t7.asm` | 重复标签、未知指令、未定义标签的错误报告 | 正确报错 |
| **OASM.ASM 自举** | 用 C 版汇编原 4004 行源码自身 | 仅剩 1 处位移范围差异 |

`test1` 的输出示例：

```
0000 8B C3            MOV  AX,BX
0002 A3 00 01         MOV  [100H],AX
0005 C6 06 00 02 05   MOV  B,[200H],5
000A 05 05 00         ADD  AX,5
000D B9 34 12         MOV  CX,1234H
0010 01 0E 00 03      ADD  [300H],CX
0014 40               INC  AX
0015 D1 E0            SHL  AX
0017 E9 E6 FF         JMP  START
001A C3               RET
001B 48 49 00         DB   'HI',0
001E 34 12            DW   1234H
```

对应 HEX：

```
:1A0100008BC3A30001C606000205050500B93412010E000340D1E0E9E6FF46
:06011A00C3484900341245
:0000000000
```
