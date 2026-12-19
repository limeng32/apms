package com.ruoyi.ai.plugin.rpa.persistence;

import org.apache.ibatis.annotations.Param;
import com.ruoyi.ai.plugin.rpa.domain.ApmsAssistantActionLog;

/**
 * RPA 助手受控动作回执 Mapper。
 */
public interface ApmsAssistantActionLogMapper
{
    int insert(ApmsAssistantActionLog log);

    /** 按 message_id 查回执（uk_message_id 唯一），用于幂等判断 */
    ApmsAssistantActionLog selectByMessageId(@Param("messageId") String messageId);
}
