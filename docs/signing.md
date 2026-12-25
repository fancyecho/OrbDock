# 发布签名

macOS 把辅助功能、屏幕录制这些授权记在应用的签名要求（designated requirement）上，每次使用时都拿正在运行的应用去核对。

| 签名方式 | 签名要求 | 更新之后 |
|---|---|---|
| 临时签名（1.4.4 及以前） | `cdhash H"…"`，也就是这一次编译的内容 | 每个新版本都算新应用，授权全部失效 |
| 固定的自签名证书 | `identifier "com.orbdock.app" and certificate leaf = H"…"` | 只要还是这张证书，授权一直有效 |

所以每个发布版本都必须用同一张证书签名。证书不需要设为受信任，也不需要装到用户的 Mac 上。

自签名证书不是苹果签发的，解决不了首次打开时“身份不明的开发者”的提示；要去掉它，只有付费开发者账号的 Developer ID 签名加公证。

## 创建证书（只做一次）

证书里的名称会随应用公开，不要写真实姓名或邮箱。下面的命令只会在提示时询问口令，不会把它留在命令历史里。

1. 建一个仓库之外的文件夹，写好证书配置：

   ```bash
   mkdir -m 700 ~/OrbDock-signing && cd ~/OrbDock-signing
   cat > certificate.cnf <<'EOF'
   [req]
   distinguished_name = name
   x509_extensions = usage
   prompt = no
   [name]
   CN = OrbDock Release
   [usage]
   basicConstraints = critical, CA:false
   keyUsage = critical, digitalSignature
   extendedKeyUsage = critical, codeSigning
   EOF
   ```

2. 生成私钥和有效期 20 年的证书。会要求设置一个口令并再输入一遍：

   ```bash
   /usr/bin/openssl req -x509 -newkey rsa:3072 -sha256 -days 7300 -config certificate.cnf -keyout key.pem -out certificate.pem
   ```

3. 打包成一个带口令的 `.p12` 文件，它就是要长期保管的备份。先输入上一步的口令，再为备份设置口令：

   ```bash
   /usr/bin/openssl pkcs12 -export -inkey key.pem -in certificate.pem -name "OrbDock Release" -out OrbDock-Release.p12
   ```

4. 导入登录钥匙串，在弹出的窗口里输入备份的口令：

   ```bash
   security import OrbDock-Release.p12 -k ~/Library/Keychains/login.keychain-db -T /usr/bin/codesign
   ```

5. 确认能看到这张证书。后面显示 `CSSMERR_TP_NOT_TRUSTED` 是正常的，不影响签名：

   ```bash
   security find-identity -p codesigning
   ```

6. 在仓库根目录里，把证书的指纹记下来并提交。指纹是公开信息，应用的签名里本来就有：

   ```bash
   /usr/bin/openssl x509 -in ~/OrbDock-signing/certificate.pem -noout -fingerprint -sha1 | sed 's/.*=//' > scripts/release-certificate.sha1
   ```

7. 按下一节备份好 `OrbDock-Release.p12`，然后删掉 `~/OrbDock-signing` 里的 `key.pem`。

也可以用图形界面：打开“钥匙串访问”，选“钥匙串访问 → 证书助理 → 创建证书”，身份类型选“自签名根证书”，证书类型选“代码签名”，并且一定要勾选“让我覆盖这些默认值”，把有效期改成 7300 天，默认的有效期很短。之后在钥匙串里选中这张证书连同私钥，导出成 `.p12` 备份；第 6 步的指纹用 `security find-certificate -c "OrbDock Release" -Z` 查看。

## 备份

- `OrbDock-Release.p12` 至少留两份，放在不同的地方，例如密码管理器的附件和一个离线的移动硬盘。
- 口令和文件分开存放。
- 私钥、`.p12` 和口令都不要放进仓库、网盘的公开链接、Issue 或 CI 日志。`.gitignore` 会挡住 `.p12`、`.pem` 和 `.key`，但不要依赖它。
- 换电脑时导入备份，不要重新创建。名称相同的新证书，在 macOS 看来仍然是另一张证书。

### 私钥丢失

已经装好的版本不受影响，但再也签不出能延续授权的版本。只能换一张新证书，代价是所有用户：

- 无法在应用内更新，因为 OrbDock 只接受与自己同一张证书签名的更新包，需要到 GitHub 手动下载；
- 装好之后要重新授权一次。

### 私钥泄露

拿到私钥的人可以做出一个假的 OrbDock。只要它在用户的 Mac 上运行起来，就会直接得到用户给过 OrbDock 的辅助功能和屏幕录制授权。自签名证书没有办法吊销，所以要立刻换一张新证书，在 Release 里说明原因，请用户手动下载新版本，并在系统设置里移除旧的 OrbDock 授权后重新授权。

### 证书到期

已经发布的版本到期后照常使用和更新，只是不能再用它签新版本。到期前换证书，代价与私钥丢失相同，所以有效期要足够长。

## 打包发布

```bash
./scripts/build_dmg.sh
```

脚本按 `scripts/release-certificate.sha1` 里的指纹找到证书并签名。第一次使用时，系统会询问是否允许 `codesign` 使用私钥，输入登录密码后选“始终允许”。遇到以下情况会中止，不会生成 DMG：

- 仓库里还没有记录证书指纹；
- 钥匙串里没有这张证书和它的私钥；
- 用 `SIGN_IDENTITY` 指定了临时签名或另一张证书。

签名时要连接苹果的时间戳服务器，所以需要联网。如果授权弹窗停留太久才确认，会报 `timestamps differ by … seconds`，重新运行一次即可。

平时调试也可以用这张证书，这样重新编译后授权仍然有效：

```bash
SIGN_IDENTITY="OrbDock Release" ./build_app.sh
```

不要在 `build_app.sh` 里去掉 `--options runtime`：没有它，同一台 Mac 上的其他程序可以把代码注入 OrbDock，借用它的授权。

## 检查

两个版本输出的 `designated` 一行应当完全相同，并且不含 `cdhash`：

```bash
codesign -d -r- OrbDock.app
```

## 第一次换用固定证书

从临时签名换到固定证书的那一次更新，签名要求必然改变，用户需要最后重新授权一次。系统设置里可能还留着旧的 OrbDock，看起来开着却不起作用，要先用“−”移除再授权。这一点写在 [README](../README.md#更新之后的授权) 里，也应当写进那个版本的发布说明。
