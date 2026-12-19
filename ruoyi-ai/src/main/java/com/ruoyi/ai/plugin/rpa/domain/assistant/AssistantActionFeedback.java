package com.ruoyi.ai.plugin.rpa.domain.assistant;

/**
 * 受控动作回执入参（仅用于传输与交叉校验，不作为落库事实源）。
 *
 * <p>messageId/sessionId/actionType/actionKey 必须与服务端原始消息审计行一致；
 * confirmed/result/errorMsg 取自客户端，且 confirmed 与 result 的合法组合只有四种：
 * false+cancelled、true+opened、true+failed、true+no-perm。
 */
public class AssistantActionFeedback
{
    private String messageId;
    private String sessionId;
    private String actionType;
    private String actionKey;
    private Boolean confirmed;
    private String result;
    private String errorMsg;

    public String getMessageId() { return messageId; }
    public void setMessageId(String messageId) { this.messageId = messageId; }
    public String getSessionId() { return sessionId; }
    public void setSessionId(String sessionId) { this.sessionId = sessionId; }
    public String getActionType() { return actionType; }
    public void setActionType(String actionType) { this.actionType = actionType; }
    public String getActionKey() { return actionKey; }
    public void setActionKey(String actionKey) { this.actionKey = actionKey; }
    public Boolean getConfirmed() { return confirmed; }
    public void setConfirmed(Boolean confirmed) { this.confirmed = confirmed; }
    public String getResult() { return result; }
    public void setResult(String result) { this.result = result; }
    public String getErrorMsg() { return errorMsg; }
    public void setErrorMsg(String errorMsg) { this.errorMsg = errorMsg; }
}
