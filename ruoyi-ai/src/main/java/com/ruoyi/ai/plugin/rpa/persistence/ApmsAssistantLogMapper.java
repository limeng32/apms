package com.ruoyi.ai.plugin.rpa.persistence;

import org.apache.ibatis.annotations.Param;
import com.ruoyi.ai.plugin.rpa.domain.ApmsAssistantLog;

/**
 * RPA 助手审计日志 Mapper。
 */
public interface ApmsAssistantLogMapper
{
    int insert(ApmsAssistantLog log);

    /** 按 message_id 查原始消息（不带 status 条件，processing 行同样可查，供反馈校验与补偿流程使用） */
    ApmsAssistantLog selectByMessageId(@Param("messageId") String messageId);

    /**
     * 条件更新：仅当当前 status = expected 时才改为 next，返回实际影响行数（0/1）。
     * 数据库条件更新是终态的唯一仲裁者，rows==1 才允许 JVM 跟随进入对应终态。
     */
    int updateStatusIfCurrent(@Param("messageId") String messageId,
                              @Param("expected") String expected,
                              @Param("next") String next,
                              @Param("errorMsg") String errorMsg);
}
