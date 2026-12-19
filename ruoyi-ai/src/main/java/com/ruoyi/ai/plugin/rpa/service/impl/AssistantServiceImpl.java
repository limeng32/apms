package com.ruoyi.ai.plugin.rpa.service.impl;

import com.ruoyi.ai.core.AiEnabled;

import java.util.Arrays;
import java.util.HashSet;
import java.util.List;
import java.util.Set;
import java.util.regex.Pattern;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.dao.DuplicateKeyException;
import org.springframework.stereotype.Service;
import com.alibaba.fastjson2.JSON;
import com.alibaba.fastjson2.JSONObject;
import com.ruoyi.common.core.domain.model.LoginUser;
import com.ruoyi.ai.core.AiRequestException;
import com.ruoyi.ai.plugin.rpa.domain.ApmsAssistantActionLog;
import com.ruoyi.ai.plugin.rpa.domain.ApmsAssistantLog;
import com.ruoyi.ai.plugin.rpa.domain.assistant.AssistantActionFeedback;
import com.ruoyi.ai.plugin.rpa.domain.assistant.AssistantChatRequest;
import com.ruoyi.ai.plugin.rpa.domain.assistant.AssistantContext;
import com.ruoyi.ai.plugin.rpa.domain.assistant.AssistantPrincipal;
import com.ruoyi.ai.plugin.rpa.persistence.ApmsAssistantActionLogMapper;
import com.ruoyi.ai.plugin.rpa.persistence.ApmsAssistantLogMapper;
import com.ruoyi.ai.plugin.rpa.service.AssistantCapabilityResolver;
import com.ruoyi.ai.plugin.rpa.service.IAssistantService;

/**
 * 请求侧助手服务：身份快照、能力路由、输入校验。
 */
@AiEnabled
@Service
public class AssistantServiceImpl implements IAssistantService
{
    private static final Logger log = LoggerFactory.getLogger(AssistantServiceImpl.class);

    private static final Pattern UUID_V4 = Pattern.compile(
            "^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-4[0-9a-fA-F]{3}-[89abAB][0-9a-fA-F]{3}-[0-9a-fA-F]{12}$");

    /** 本批回执只接受四个执行终态；no-perm 保持 kebab-case，与前端逐字一致 */
    private static final Set<String> RESULTS = new HashSet<>(
            Arrays.asList("opened", "cancelled", "failed", "no-perm"));

    @Autowired
    private AssistantCapabilityResolver capabilityResolver;

    @Autowired
    private ApmsAssistantLogMapper assistantLogMapper;

    @Autowired
    private ApmsAssistantActionLogMapper actionLogMapper;

    @Override
    public AssistantPrincipal buildPrincipal(LoginUser loginUser)
    {
        Set<String> permissions = loginUser == null ? null : loginUser.getPermissions();
        Long userId = loginUser == null ? null : loginUser.getUserId();
        String userName = loginUser == null ? null : loginUser.getUsername();
        return new AssistantPrincipal(userId, userName, permissions,
                capabilityResolver.resolvePaths(userId), capabilityResolver.suggestions());
    }

    @Override
    public List<String> capabilityPaths(Long userId)
    {
        return capabilityResolver.resolvePathList(userId);
    }

    @Override
    public List<String> suggestions()
    {
        return capabilityResolver.suggestions();
    }

    @Override
    public void validate(AssistantChatRequest request)
    {
        if (request == null)
        {
            throw new AiRequestException(400, "请求体不能为空");
        }
        String sessionId = request.getSessionId();
        if (sessionId == null || !UUID_V4.matcher(sessionId.trim()).matches())
        {
            throw new AiRequestException(400, "sessionId 必须是 UUID v4");
        }
        String message = request.getMessage();
        if (message == null || message.trim().isEmpty())
        {
            throw new AiRequestException(400, "message 不能为空");
        }
        if (message.trim().length() > 1000)
        {
            throw new AiRequestException(400, "message 长度不能超过 1000 字符");
        }
        request.setMessage(message.trim());
        request.setSessionId(sessionId.trim());

        AssistantContext context = request.getContext();
        if (context != null)
        {
            String route = context.getRoute();
            if (route != null)
            {
                route = route.trim();
                if (route.length() > 200 || !route.startsWith("/") || route.contains("//")
                        || route.contains("://") || containsControl(route))
                {
                    throw new AiRequestException(400, "context.route 非法");
                }
                context.setRoute(route);
            }
            String pageTitle = context.getPageTitle();
            if (pageTitle != null)
            {
                pageTitle = pageTitle.trim();
                if (pageTitle.length() > 100 || containsControl(pageTitle))
                {
                    throw new AiRequestException(400, "context.pageTitle 非法");
                }
                context.setPageTitle(pageTitle);
            }
            if (context.getEntityId() != null && context.getEntityId() <= 0)
            {
                throw new AiRequestException(400, "context.entityId 必须为正整数");
            }
        }
    }

    @Override
    public void validateActionFeedback(AssistantActionFeedback f)
    {
        if (f == null)
        {
            throw new AiRequestException(400, "请求体不能为空");
        }
        f.setMessageId(trimToNull(f.getMessageId()));
        f.setSessionId(trimToNull(f.getSessionId()));
        f.setActionType(trimToNull(f.getActionType()));
        f.setActionKey(trimToNull(f.getActionKey()));
        f.setResult(trimToNull(f.getResult()));
        f.setErrorMsg(trimToNull(f.getErrorMsg()));

        if (f.getMessageId() == null || f.getMessageId().length() > 64)
        {
            throw new AiRequestException(400, "messageId 非法");
        }
        if (f.getSessionId() == null || !UUID_V4.matcher(f.getSessionId()).matches())
        {
            throw new AiRequestException(400, "sessionId 必须是 UUID v4");
        }
        if (f.getActionType() == null || f.getActionType().length() > 32)
        {
            throw new AiRequestException(400, "actionType 非法");
        }
        if (f.getActionKey() == null || f.getActionKey().length() > 64)
        {
            throw new AiRequestException(400, "actionKey 非法");
        }
        if (f.getConfirmed() == null)
        {
            throw new AiRequestException(400, "confirmed 不能为空");
        }
        if (f.getResult() == null || !RESULTS.contains(f.getResult()))
        {
            throw new AiRequestException(400, "result 必须是 opened/cancelled/failed/no-perm 之一");
        }
        // 完整合法组合只有四种，与数据库 chk_action_decision 同源
        boolean validDecision = (Boolean.FALSE.equals(f.getConfirmed()) && "cancelled".equals(f.getResult()))
                || (Boolean.TRUE.equals(f.getConfirmed()) && !"cancelled".equals(f.getResult()));
        if (!validDecision)
        {
            throw new AiRequestException(400, "confirmed 与 result 组合非法");
        }
        if (f.getErrorMsg() != null && f.getErrorMsg().length() > 500)
        {
            f.setErrorMsg(f.getErrorMsg().substring(0, 500));
        }
    }

    @Override
    public void submitActionFeedback(AssistantActionFeedback f, LoginUser loginUser)
    {
        Long userId = loginUser.getUserId();

        // 步骤 3/4：查无或非本人一律相同 404，避免跨账号探测消息存在性；
        // selectByMessageId 不带 status 条件，processing 窗口内的回执同样可校验。
        ApmsAssistantLog message = assistantLogMapper.selectByMessageId(f.getMessageId());
        if (message == null || message.getUserId() == null || !message.getUserId().equals(userId))
        {
            throw new AiRequestException(404, "消息不存在");
        }

        // 步骤 5：sessionId 一致性仅用于发现会话错配，不承担鉴权
        if (message.getSessionId() == null || !message.getSessionId().equals(f.getSessionId()))
        {
            throw new AiRequestException(400, "sessionId 与原始消息不一致");
        }

        // 步骤 6/7：服务端 action_json 是事实源；本批只受理 openDialog，语义键取 dialogKey
        String actionJson = message.getActionJson();
        String serverType = null;
        String serverKey = null;
        if (actionJson != null && !actionJson.isEmpty())
        {
            try
            {
                JSONObject action = JSON.parseObject(actionJson);
                serverType = action.getString("type");
                serverKey = action.getString("dialogKey");
            }
            catch (Exception e)
            {
                log.warn("[assistant] action_json parse failed, messageId={}", f.getMessageId());
            }
        }
        if (!"openDialog".equals(serverType) || serverKey == null)
        {
            throw new AiRequestException(400, "该消息不含可回执的受控动作");
        }
        if (!serverType.equals(f.getActionType()) || !serverKey.equals(f.getActionKey()))
        {
            throw new AiRequestException(400, "actionType/actionKey 与原始动作不一致");
        }

        // 步骤 8：已存在回执直接幂等成功，不二次插入、不更新
        if (actionLogMapper.selectByMessageId(f.getMessageId()) != null)
        {
            return;
        }

        ApmsAssistantActionLog row = new ApmsAssistantActionLog();
        // 以下字段全部取自服务端原始记录/登录态，不信任客户端
        row.setSessionId(message.getSessionId());
        row.setMessageId(message.getMessageId());
        row.setUserId(userId);
        row.setUserName(loginUser.getUsername());
        row.setActionType(serverType);
        row.setActionKey(serverKey);
        row.setActionJson(actionJson);
        // 仅这三项取自客户端（已通过步骤 1 校验）
        row.setConfirmed(Boolean.TRUE.equals(f.getConfirmed()) ? "1" : "0");
        row.setResult(f.getResult());
        row.setErrorMsg(f.getErrorMsg());
        try
        {
            actionLogMapper.insert(row);
        }
        catch (DuplicateKeyException dup)
        {
            // 并发重复提交撞 uk_message_id：按幂等成功返回，不向客户端报错
            log.info("[assistant] duplicate action feedback ignored, messageId={}", f.getMessageId());
        }
    }

    private static String trimToNull(String value)
    {
        if (value == null)
        {
            return null;
        }
        String trimmed = value.trim();
        return trimmed.isEmpty() ? null : trimmed;
    }

    private boolean containsControl(String value)
    {
        for (int i = 0; i < value.length(); i++)
        {
            if (Character.isISOControl(value.charAt(i)))
            {
                return true;
            }
        }
        return false;
    }
}
