package com.ruoyi.ai.plugin.rpa.domain;

import java.util.Date;

/**
 * RPA 助手受控动作客户端回执 apms_assistant_action_log。
 *
 * <p>注意：这是客户端上报的执行结果，只能证明「该用户的客户端针对一条服务端验证过的动作上报了某结果」，
 * 不能证明弹窗真的打开或业务数据发生变化。confirmed（用户决策）与 result（执行终态）是两个正交维度。
 */
public class ApmsAssistantActionLog
{
    private Long id;
    /** 复制自服务端原始消息审计行，不直接采用入参 */
    private String sessionId;
    private String messageId;
    private Long userId;
    private String userName;
    /** 解析自服务端 action_json */
    private String actionType;
    /** 解析自服务端 action_json 的 dialogKey */
    private String actionKey;
    /** 服务端原始 action_json 原样落库 */
    private String actionJson;
    /** '1'=点击确认执行，'0'=点击取消 */
    private String confirmed;
    /** opened / cancelled / failed / no-perm */
    private String result;
    private String errorMsg;
    private Date createTime;

    public Long getId() { return id; }
    public void setId(Long id) { this.id = id; }
    public String getSessionId() { return sessionId; }
    public void setSessionId(String sessionId) { this.sessionId = sessionId; }
    public String getMessageId() { return messageId; }
    public void setMessageId(String messageId) { this.messageId = messageId; }
    public Long getUserId() { return userId; }
    public void setUserId(Long userId) { this.userId = userId; }
    public String getUserName() { return userName; }
    public void setUserName(String userName) { this.userName = userName; }
    public String getActionType() { return actionType; }
    public void setActionType(String actionType) { this.actionType = actionType; }
    public String getActionKey() { return actionKey; }
    public void setActionKey(String actionKey) { this.actionKey = actionKey; }
    public String getActionJson() { return actionJson; }
    public void setActionJson(String actionJson) { this.actionJson = actionJson; }
    public String getConfirmed() { return confirmed; }
    public void setConfirmed(String confirmed) { this.confirmed = confirmed; }
    public String getResult() { return result; }
    public void setResult(String result) { this.result = result; }
    public String getErrorMsg() { return errorMsg; }
    public void setErrorMsg(String errorMsg) { this.errorMsg = errorMsg; }
    public Date getCreateTime() { return createTime; }
    public void setCreateTime(Date createTime) { this.createTime = createTime; }
}
