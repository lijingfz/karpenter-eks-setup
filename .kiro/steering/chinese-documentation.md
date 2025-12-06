---
inclusion: always
---

# 中文文档规范

## 代码注释规范

所有代码注释必须使用中文编写，包括但不限于：

- 函数和方法的文档注释
- 类和接口的说明注释
- 复杂逻辑的行内注释
- TODO、FIXME 等标记注释

### 注释示例

```python
# 正确示例
def calculate_total(items):
    """
    计算商品总价
    
    参数:
        items: 商品列表，每个商品包含价格和数量
    
    返回:
        float: 商品总价
    """
    total = 0
    for item in items:
        # 计算单个商品的小计
        total += item['price'] * item['quantity']
    return total
```

```javascript
// 正确示例
/**
 * 获取用户信息
 * @param {string} userId - 用户ID
 * @returns {Promise<Object>} 用户信息对象
 */
async function getUserInfo(userId) {
    // 从缓存中查找用户信息
    const cached = cache.get(userId);
    if (cached) {
        return cached;
    }
    
    // 从数据库获取用户信息
    const user = await db.users.findById(userId);
    return user;
}
```

## 项目文档规范

所有项目说明文件必须使用中文编写，包括：

- README.md - 项目说明文档
- CHANGELOG.md - 变更日志
- CONTRIBUTING.md - 贡献指南
- API.md - API 文档
- 其他 .md 文档文件

### 文档结构要求

README.md 应包含以下部分：

1. **项目简介** - 简要说明项目的目的和功能
2. **功能特性** - 列出主要功能
3. **安装说明** - 详细的安装步骤
4. **使用方法** - 基本使用示例
5. **配置说明** - 配置选项说明
6. **开发指南** - 本地开发环境搭建
7. **许可证** - 开源许可证信息

## 命名规范

虽然代码中的变量名、函数名等标识符应使用英文（遵循编程语言惯例），但注释和文档说明必须使用中文。

### 示例

```python
# 正确：变量名用英文，注释用中文
user_name = "张三"  # 用户姓名
order_count = 10    # 订单数量

# 错误：不要使用拼音
yonghu_mingzi = "张三"  # 避免使用拼音命名
```

## Git 提交信息

Git 提交信息也应使用中文：

```
feat: 添加用户登录功能
fix: 修复订单计算错误
docs: 更新 API 文档
refactor: 重构数据库查询逻辑
```

## 注意事项

- 保持注释简洁明了，避免冗余
- 复杂算法和业务逻辑必须添加详细注释
- 定期更新文档，确保与代码同步
- 使用规范的中文标点符号
