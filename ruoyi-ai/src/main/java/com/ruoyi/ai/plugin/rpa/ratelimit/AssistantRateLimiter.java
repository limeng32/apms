package com.ruoyi.ai.plugin.rpa.ratelimit;

import com.ruoyi.ai.core.AiEnabled;

import java.util.Collections;
import java.util.List;
import java.util.regex.Pattern;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.stereotype.Component;
import com.ruoyi.common.constant.CacheConstants;
import com.ruoyi.ai.core.AiRequestException;
import org.springframework.data.redis.core.RedisTemplate;
import org.springframework.data.redis.core.script.RedisScript;

/**
 * RPA 助手按 userId 限流。
 *
 * <p>不扩展 LimitType（当前只有 DEFAULT/IP）；复用项目已有的 Redis Lua limitScript，
 * key 独立到 assistant:user:{userId}，避免所有用户共享全局额度。
 */
@AiEnabled
@Component
public class AssistantRateLimiter
{
    /** 动作回执独立限流命名空间；Controller 只允许传本类常量，不接受外部字符串 */
    public static final String NS_FEEDBACK = "feedback";

    private static final Pattern NAMESPACE_PATTERN = Pattern.compile("^[a-z0-9-]{1,16}$");

    @Autowired
    private RedisTemplate<Object, Object> redisTemplate;

    @Autowired
    private RedisScript<Long> limitScript;

    /**
     * 聊天限流：签名与 key 字节级不变（namespace=null → assistant:user:{userId}）。
     */
    public void check(Long userId, int count, int timeSeconds)
    {
        check(null, userId, count, timeSeconds);
    }

    /**
     * 按命名空间隔离的限流入口。
     *
     * @param namespace null 表示聊天默认域；非空时只允许 [a-z0-9-]{1,16}（防 Redis key 注入）
     */
    public void check(String namespace, Long userId, int count, int timeSeconds)
    {
        if (namespace != null && !namespace.isEmpty() && !NAMESPACE_PATTERN.matcher(namespace).matches())
        {
            throw new AiRequestException(400, "非法限流命名空间");
        }
        String scope = (namespace == null || namespace.isEmpty()) ? "" : namespace + ":";
        String key = CacheConstants.RATE_LIMIT_KEY + "assistant:" + scope + "user:" + userId;
        List<Object> keys = Collections.singletonList((Object) key);
        Long number = redisTemplate.execute(limitScript, keys, count, timeSeconds);
        if (number == null || number.intValue() > count)
        {
            throw new AiRequestException(429, "请求过于频繁，请稍后再试");
        }
    }
}
