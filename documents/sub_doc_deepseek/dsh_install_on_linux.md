# linux下安装deepseek harness并配置区域网内反向代理。

## 第一阶段：后端

### （1）[可选]安装最新的node 
已经安装则跳过。官网：https://nodejs.org/zh-cn/download

```
curl -o- https://raw.githubusercontent.com/nvm-sh/nvm/v0.40.6/install.sh | bash

. "$HOME/.nvm/nvm.sh"

nvm install 24

node -v # Should print "v24.19.0".

npm -v # Should print "11.17.0".
```

### （2）安装deepseek harness 
有别于官网安装方式，要全局安装。
```
npm install -g  @deepseek-ai/dsh

added 522 packages in 46s

66 packages are looking for funding
  run `npm fund` for details
#查看版本
dsh --version
0.1.0-rc.6
```

卸载方法：
```
npm uninstall -g @deepseek-ai/dsh

removed 522 packages in 543ms
```
