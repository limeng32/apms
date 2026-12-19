package com.ruoyi.ai.plugin.rpa.service;

import java.util.List;
import com.ruoyi.common.core.domain.model.LoginUser;
import com.ruoyi.ai.plugin.rpa.domain.assistant.AssistantActionFeedback;
import com.ruoyi.ai.plugin.rpa.domain.assistant.AssistantChatRequest;
import com.ruoyi.ai.plugin.rpa.domain.assistant.AssistantPrincipal;

/**
 * RPA 助手请求侧服务（身份快照、能力路由、输入校验）。
 * SSE 流式编排位于 ruoyi-framework（AssistantStreamService），避免 system 模块依赖 webmvc。
 */
public interface IAssistantService
{
    AssistantPrincipal buildPrincipal(LoginUser loginUser);

    List<String> capabilityPaths(Long userId);

    List<String> suggestions();

    void validate(AssistantChatRequest request);

    /** 回执校验链步骤 1：DTO 格式、result 枚举与 confirmed/result 合法组合 */
    void validateActionFeedback(AssistantActionFeedback feedback);

    /** 回执校验链步骤 3-8：归属/session/action_json 交叉校验与幂等落库（限流由 Controller 在步骤 2 执行） */
    void submitActionFeedback(AssistantActionFeedback feedback, LoginUser loginUser);
}
