package com.ruoyi.ai.plugin.rpa.stream;

import com.ruoyi.ai.core.AiEnabled;

import java.io.IOException;
import java.util.LinkedHashMap;
import java.util.Map;
import java.util.UUID;
import java.util.concurrent.ScheduledExecutorService;
import java.util.concurrent.ScheduledFuture;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicBoolean;
import java.util.concurrent.atomic.AtomicReference;
import java.util.concurrent.locks.ReentrantLock;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.beans.factory.annotation.Qualifier;
import org.springframework.dao.DuplicateKeyException;
import org.springframework.http.MediaType;
import org.springframework.scheduling.concurrent.ThreadPoolTaskExecutor;
import org.springframework.stereotype.Service;
import org.springframework.web.servlet.mvc.method.annotation.SseEmitter;
import com.alibaba.fastjson2.JSON;
import com.ruoyi.ai.plugin.rpa.domain.ApmsAssistantLog;
import com.ruoyi.ai.plugin.rpa.domain.assistant.AssistantAction;
import com.ruoyi.ai.plugin.rpa.domain.assistant.AssistantChatRequest;
import com.ruoyi.ai.plugin.rpa.domain.assistant.AssistantPrincipal;
import com.ruoyi.ai.plugin.rpa.domain.assistant.AssistantReply;
import com.ruoyi.ai.plugin.rpa.persistence.ApmsAssistantLogMapper;
import com.ruoyi.ai.plugin.rpa.service.AssistantProvider;

/**
 * 助手 SSE 流式编排（放在 framework：system 模块不依赖 spring-webmvc）。
 *
 * <p>M1 不在后端 sleep：规则回答一次发送后立即 done；逐字效果由前端打字机负责。
 *
 * <p>M3 两阶段审计状态机（详细设计见 .trae/documents/rpa-controlled-action-plan.md §5.3.4）：
 * <pre>
 * PENDING --insert processing + CAS--&gt; PROCESSING --条件更新 success rows=1--&gt; SUCCESS（随后才发 done）
 * PENDING/PROCESSING --超时/断连/异常--&gt; ERROR/ABORTED（条件更新 + 0 行补偿 insert）
 * </pre>
 *
 * <p>三条不变式：
 * <ul>
 *   <li>I1：SUCCESS 严格 DB 先行（rows==1 才允许 JVM=SUCCESS）；ERROR/ABORTED 可 JVM 先行但必须有限重试收敛；</li>
 *   <li>I2：uk_message_id 保证一消息一行，重复键/0 行均有显式分支；</li>
 *   <li>I3：每个业务事件的「状态检查 + send」在同一把 terminalLock 临界区内，终态确定后零业务事件流出。</li>
 * </ul>
 */
@AiEnabled
@Service
public class AssistantStreamService
{
    private static final Logger log = LoggerFactory.getLogger(AssistantStreamService.class);

    private static final String PROVIDER = "pseudo";
    private static final String VERSION = "v1";
    private static final int HEARTBEAT_SECONDS = 15;

    /** DB 收敛重试：3 次，锁外退避 50/200/500ms */
    private static final long[] RETRY_BACKOFF_MS = { 50L, 200L, 500L };

    @Autowired
    private AssistantProvider assistantProvider;

    @Autowired
    private ApmsAssistantLogMapper assistantLogMapper;

    @Autowired
    @Qualifier("threadPoolTaskExecutor")
    private ThreadPoolTaskExecutor streamExecutor;

    @Autowired
    @Qualifier("scheduledExecutorService")
    private ScheduledExecutorService scheduler;

    public void streamChat(AssistantChatRequest request, AssistantPrincipal principal, SseEmitter emitter)
    {
        String messageId = UUID.randomUUID().toString();
        StreamContext ctx = new StreamContext(request, principal, messageId);

        ScheduledFuture<?> heartbeat = scheduler.scheduleAtFixedRate(() -> {
            try
            {
                // 心跳不是业务事件，维持独立发送路径，不经 terminalLock / sendIfAlive
                emitter.send(SseEmitter.event().comment("heartbeat"));
            }
            catch (Throwable ignored)
            {
                // 客户端断开或流已结束，交给 onCompletion/终态处理
            }
        }, HEARTBEAT_SECONDS, HEARTBEAT_SECONDS, TimeUnit.SECONDS);

        emitter.onCompletion(() -> {
            if (!ctx.doneSent.get())
            {
                transitionTo(ctx, Terminal.ABORTED, "client-closed");
            }
        });
        emitter.onError(ex -> transitionTo(ctx, Terminal.ABORTED, "client-error"));
        emitter.onTimeout(() -> transitionTo(ctx, Terminal.ERROR, "TIMEOUT"));

        streamExecutor.execute(() -> {
            try
            {
                // 先取得回答与动作快照，processing 行必须携带 action_json：
                // 回执校验在 processing 窗口内也要能读到服务端原始动作。
                AssistantReply reply = assistantProvider.reply(request, principal);
                ctx.answer.set(reply.getAnswer());
                ctx.intent.set(reply.getIntent());
                AssistantAction action = reply.getAction();
                if (action != null)
                {
                    ctx.actionJson.set(JSON.toJSONString(action));
                }

                // 阶段一：insert processing（rows>0 才算审计已持久化）+ 锁内争夺流控制权
                boolean auditPersisted = insertProcessing(ctx);
                ctx.terminalLock.lock();
                try
                {
                    if (!ctx.state.compareAndSet(Terminal.PENDING, Terminal.PROCESSING))
                    {
                        // 回调已抢先定终态，工作线程不再发送任何事件
                        return;
                    }
                }
                finally
                {
                    ctx.terminalLock.unlock();
                }

                // 阶段二：检查与单次 send 同临界区；任一时间点回调夺权，下一事件即停发
                if (!sendIfAlive(ctx, emitter, "meta", meta(messageId)))
                {
                    return;
                }
                if (reply.getAnswer() != null && !reply.getAnswer().isEmpty())
                {
                    // M1 一次性发送完整回答，不 sleep；前端负责打字机
                    if (!sendIfAlive(ctx, emitter, "delta", single("text", reply.getAnswer())))
                    {
                        return;
                    }
                }
                if (action != null)
                {
                    boolean openDialog = "openDialog".equals(action.getType());
                    if (!openDialog || auditPersisted)
                    {
                        if (!sendIfAlive(ctx, emitter, "action", action))
                        {
                            return;
                        }
                    }
                    else
                    {
                        // 审计行未持久化：受控动作不下发，避免用户确认后回执永久 404；导航不受影响
                        String pause = "…受控打开动作已暂停（审计记录暂不可用），可手动进入页面操作…";
                        if (!sendIfAlive(ctx, emitter, "delta", single("text", pause)))
                        {
                            return;
                        }
                    }
                }

                boolean controlledDialog = action != null && "openDialog".equals(action.getType());

                // 阶段三：DB 条件更新仲裁 success，rows==1 后才允许 JVM=SUCCESS、才发 done。
                // openDialog 为保证「先有消息审计、后有回执」必须强一致；navigate 维持 M1 容错。
                if (!convergeSuccess(ctx))
                {
                    if (ctx.state.get() != Terminal.PROCESSING)
                    {
                        return; // 回调已夺权终态，放弃收敛、不发 done
                    }
                    if (controlledDialog)
                    {
                        // DB 持续不可收敛：不发 done；best-effort error 后关闭流，
                        // onCompletion 会再走一次 ABORTED 收敛（若 DB 恢复则落 aborted，否则留 processing + 告警）。
                        sendIfAlive(ctx, emitter, "error",
                                error("AUDIT_UNAVAILABLE", "回答已生成，但会话记录暂时不可用", true));
                        try { emitter.complete(); } catch (Throwable ignored) { /* 客户端可能已断开 */ }
                        return;
                    }
                    // navigate / 纯问答：审计不可用不牺牲可用性，仍发 done；
                    // 随后显式以 ABORTED + audit-success-unavailable 收敛（doneSent=true 后
                    // onCompletion 会跳过，不能依赖它）。若 DB 实际已是 success，条件更新 0 行且不覆盖。
                    log.error("[assistant] assistant.audit.converge.fail messageId={} target=success "
                            + "action=navigate-tolerant-done", ctx.messageId);
                    boolean doneSent = sendDoneWithoutSuccess(ctx, emitter);
                    transitionTo(ctx, Terminal.ABORTED,
                            doneSent ? "audit-success-unavailable" : "done-send-failed");
                    return;
                }

                // DB 已确认 success：done 在同一把锁内发送，回调无法插入
                sendDone(ctx, emitter);
            }
            catch (IOException | IllegalStateException e)
            {
                // 业务事件发送中断：条件更新 processing -> aborted；rows!=1 说明回调已收敛，不抢写
                transitionTo(ctx, Terminal.ABORTED, "client-disconnected");
            }
            catch (Throwable e)
            {
                log.error("[assistant] stream failed, messageId={}", messageId, e);
                // 先定终态，避免 emitter.complete() 触发的 onCompletion 把终态误置为 aborted
                transitionTo(ctx, Terminal.ERROR, e.getMessage());
                try
                {
                    send(emitter, "error", error("INTERNAL_ERROR", "助手暂时不可用，请稍后重试", true));
                    emitter.complete();
                }
                catch (Throwable ignored)
                {
                    // 客户端可能已断开
                }
            }
            finally
            {
                heartbeat.cancel(false);
            }
        });
    }

    /**
     * 阶段一：插入 processing 行。重复键说明回调补偿 insert 可能已先到，重读判定：
     * 只有 existing=processing 才视为审计已持久化；已终态则返回 false，随后 CAS 也会失败。
     */
    private boolean insertProcessing(StreamContext ctx)
    {
        try
        {
            return assistantLogMapper.insert(buildRow(ctx, Terminal.PROCESSING, null)) > 0;
        }
        catch (DuplicateKeyException dup)
        {
            try
            {
                ApmsAssistantLog existing = assistantLogMapper.selectByMessageId(ctx.messageId);
                return existing != null && Terminal.PROCESSING.name().toLowerCase().equals(existing.getStatus());
            }
            catch (Throwable e)
            {
                log.error("[assistant] processing reread after duplicate failed, messageId={}", ctx.messageId, e);
                return false;
            }
        }
        catch (Throwable e)
        {
            log.error("[assistant] processing insert failed, messageId={}", ctx.messageId, e);
            return false;
        }
    }

    /**
     * 原子「状态检查 + 单次业务事件发送」：检查与 send 都在 terminalLock 内，
     * 回调在 send 期间只能等待，因此不存在检查后、发送前被夺权的窗口。
     *
     * @return false 表示已进入非 PROCESSING 终态，调用方必须立即停止后续事件
     */
    private boolean sendIfAlive(StreamContext ctx, SseEmitter emitter, String event, Object data)
            throws IOException
    {
        ctx.terminalLock.lock();
        try
        {
            if (ctx.state.get() != Terminal.PROCESSING)
            {
                return false;
            }
            send(emitter, event, data);
            return true;
        }
        finally
        {
            ctx.terminalLock.unlock();
        }
    }

    /**
     * 成功收敛：3 次尝试，每次锁内检查 PROCESSING + 条件更新 processing->success；
     * rows==1 才置 JVM=SUCCESS。异常与 0 行都在锁外退避后复查。
     *
     * @return true=DB 已确认 success；false=重试耗尽或回调已夺权（调用方需再看 state 区分）
     */
    private boolean convergeSuccess(StreamContext ctx)
    {
        RuntimeException lastError = null;
        for (int attempt = 1; attempt <= RETRY_BACKOFF_MS.length; attempt++)
        {
            ctx.terminalLock.lock();
            try
            {
                if (ctx.state.get() != Terminal.PROCESSING)
                {
                    return false;
                }
                try
                {
                    int rows = assistantLogMapper.updateStatusIfCurrent(
                            ctx.messageId, "processing", "success", null);
                    if (rows == 1)
                    {
                        ctx.state.set(Terminal.SUCCESS);
                        return true;
                    }
                    // rows==0：行不存在或已被他处改状态，退避后下轮复查
                }
                catch (RuntimeException dbEx)
                {
                    // 必须在循环内接住，否则异常逃逸重试循环
                    lastError = dbEx;
                }
            }
            finally
            {
                ctx.terminalLock.unlock();
            }
            if (attempt < RETRY_BACKOFF_MS.length)
            {
                sleepBackoff(attempt);
            }
        }
        log.error("[assistant] assistant.audit.converge.fail messageId={} target=success",
                ctx.messageId, lastError);
        return false;
    }

    /**
     * navigate 容错路径：不要求 DB success，仍在锁内发送 done。
     *
     * @return true=done 已写出；false=状态已被回调夺权或发送失败
     */
    private boolean sendDoneWithoutSuccess(StreamContext ctx, SseEmitter emitter)
    {
        ctx.terminalLock.lock();
        try
        {
            if (ctx.state.get() != Terminal.PROCESSING)
            {
                return false;
            }
            send(emitter, "done", single("finishReason", "stop"));
            ctx.doneSent.set(true);
            try { emitter.complete(); } catch (Throwable ignored) { /* 客户端可能已断开 */ }
            return true;
        }
        catch (IOException | IllegalStateException doneFail)
        {
            return false;
        }
        finally
        {
            ctx.terminalLock.unlock();
        }
    }

    /** DB 已 success 后发送 done；done 发送失败的极小窗口内把审计如实纠正为 aborted。 */
    private void sendDone(StreamContext ctx, SseEmitter emitter)
    {
        boolean doneSent = false;
        ctx.terminalLock.lock();
        try
        {
            send(emitter, "done", single("finishReason", "stop"));
            ctx.doneSent.set(true);
            doneSent = true;
            emitter.complete();
        }
        catch (IOException | IllegalStateException doneFail)
        {
            if (!doneSent)
            {
                // success 已落库但 done 未发出：条件更新 success->aborted 纠正；
                // 更新失败只告警（DB=success/JVM=ABORTED 属保守方向），不伪造成功。
                ctx.state.set(Terminal.ABORTED);
                try
                {
                    int rows = assistantLogMapper.updateStatusIfCurrent(
                            ctx.messageId, "success", "aborted", "done-send-failed");
                    if (rows != 1)
                    {
                        log.error("[assistant] assistant.audit.converge.fail messageId={} target=aborted-from-success rows=0",
                                ctx.messageId);
                    }
                }
                catch (RuntimeException dbEx)
                {
                    log.error("[assistant] assistant.audit.converge.fail messageId={} target=aborted-from-success",
                            ctx.messageId, dbEx);
                }
            }
        }
        finally
        {
            ctx.terminalLock.unlock();
        }
    }

    /**
     * 回调/异常统一终态入口：锁内 CAS PENDING/PROCESSING -> target（首个终态胜出），
     * 随后以与工作线程对称的 3 次锁外退避把 DB 收敛到同一终态。
     */
    private void transitionTo(StreamContext ctx, Terminal target, String errorMsg)
    {
        ctx.terminalLock.lock();
        try
        {
            boolean won = ctx.state.compareAndSet(Terminal.PENDING, target)
                    || ctx.state.compareAndSet(Terminal.PROCESSING, target);
            if (!won)
            {
                return;
            }
        }
        finally
        {
            ctx.terminalLock.unlock();
        }

        String next = target.name().toLowerCase();
        String safeError = truncate(errorMsg, 500);
        RuntimeException lastError = null;

        for (int attempt = 1; attempt <= RETRY_BACKOFF_MS.length; attempt++)
        {
            ctx.terminalLock.lock();
            try
            {
                int rows = assistantLogMapper.updateStatusIfCurrent(
                        ctx.messageId, "processing", next, safeError);
                if (rows == 1)
                {
                    return;
                }
                // rows==0：行还不存在（PENDING 阶段断连）或已被他处定终态，重读区分
                ApmsAssistantLog existing = assistantLogMapper.selectByMessageId(ctx.messageId);
                if (existing == null)
                {
                    // 补偿插入终态行；若工作线程同时插入 processing，下一轮靠重复键重读再条件更新
                    try
                    {
                        assistantLogMapper.insert(buildRow(ctx, target, safeError));
                        return;
                    }
                    catch (DuplicateKeyException dup)
                    {
                        // 工作线程 processing insert 抢先提交，下一轮 update processing->target
                    }
                }
                else if (!"processing".equals(existing.getStatus()))
                {
                    // DB 已是终态：首个终态胜出，不覆盖
                    return;
                }
                // existing=processing 但条件更新 0 行（理论上不应发生）：退避后重试
            }
            catch (RuntimeException dbEx)
            {
                lastError = dbEx;
            }
            finally
            {
                ctx.terminalLock.unlock();
            }
            if (attempt < RETRY_BACKOFF_MS.length)
            {
                sleepBackoff(attempt);
            }
        }
        log.error("[assistant] assistant.audit.converge.fail messageId={} target={}",
                ctx.messageId, next, lastError);
    }

    private ApmsAssistantLog buildRow(StreamContext ctx, Terminal status, String errorMsg)
    {
        ApmsAssistantLog row = new ApmsAssistantLog();
        row.setSessionId(ctx.request.getSessionId());
        row.setMessageId(ctx.messageId);
        row.setUserId(ctx.principal.getUserId());
        row.setUserName(ctx.principal.getUserName());
        row.setQuestion(ctx.request.getMessage());
        row.setAnswer(ctx.answer.get());
        row.setIntent(ctx.intent.get());
        row.setActionJson(ctx.actionJson.get());
        row.setProvider(PROVIDER);
        row.setStatus(status.name().toLowerCase());
        row.setErrorMsg(truncate(errorMsg, 500));
        return row;
    }

    private void sleepBackoff(int attempt)
    {
        try
        {
            Thread.sleep(RETRY_BACKOFF_MS[attempt - 1]);
        }
        catch (InterruptedException ie)
        {
            Thread.currentThread().interrupt();
        }
    }

    private Map<String, Object> meta(String messageId)
    {
        Map<String, Object> map = new LinkedHashMap<>();
        map.put("messageId", messageId);
        map.put("provider", PROVIDER);
        map.put("version", VERSION);
        return map;
    }

    private Map<String, Object> single(String key, Object value)
    {
        Map<String, Object> map = new LinkedHashMap<>();
        map.put(key, value);
        return map;
    }

    private Map<String, Object> error(String code, String msg, boolean retryable)
    {
        Map<String, Object> map = new LinkedHashMap<>();
        map.put("code", code);
        map.put("msg", msg);
        map.put("retryable", retryable);
        return map;
    }

    private void send(SseEmitter emitter, String event, Object data) throws IOException
    {
        emitter.send(SseEmitter.event().name(event).data(data, MediaType.APPLICATION_JSON));
    }

    private String truncate(String value, int max)
    {
        if (value == null)
        {
            return null;
        }
        return value.length() <= max ? value : value.substring(0, max);
    }

    private enum Terminal
    {
        PENDING, PROCESSING, SUCCESS, ERROR, ABORTED
    }

    private static class StreamContext
    {
        private final AssistantChatRequest request;
        private final AssistantPrincipal principal;
        private final String messageId;
        private final AtomicReference<String> answer = new AtomicReference<>();
        private final AtomicReference<String> intent = new AtomicReference<>();
        private final AtomicReference<String> actionJson = new AtomicReference<>();
        /** 每流一把：终态 CAS、事件检查+发送、DB 状态仲裁均与之关联 */
        private final ReentrantLock terminalLock = new ReentrantLock();
        private final AtomicReference<Terminal> state = new AtomicReference<>(Terminal.PENDING);
        private final AtomicBoolean doneSent = new AtomicBoolean(false);

        StreamContext(AssistantChatRequest request, AssistantPrincipal principal, String messageId)
        {
            this.request = request;
            this.principal = principal;
            this.messageId = messageId;
        }
    }
}
