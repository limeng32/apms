package com.ruoyi.ai.plugin.rpa.stream;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertTrue;

import java.io.IOException;
import java.lang.reflect.Field;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.Collections;
import java.util.HashSet;
import java.util.List;
import java.util.Map;
import java.util.Set;
import java.util.concurrent.ConcurrentHashMap;
import java.util.concurrent.CopyOnWriteArrayList;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.concurrent.Future;
import java.util.concurrent.ScheduledExecutorService;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicInteger;
import java.util.concurrent.atomic.AtomicReference;
import java.util.function.BooleanSupplier;
import java.util.function.Consumer;
import java.util.regex.Matcher;
import java.util.regex.Pattern;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.springframework.dao.DuplicateKeyException;
import org.springframework.scheduling.concurrent.ThreadPoolTaskExecutor;
import org.springframework.web.servlet.mvc.method.annotation.SseEmitter;
import com.ruoyi.ai.plugin.rpa.domain.ApmsAssistantLog;
import com.ruoyi.ai.plugin.rpa.domain.assistant.AssistantAction;
import com.ruoyi.ai.plugin.rpa.domain.assistant.AssistantChatRequest;
import com.ruoyi.ai.plugin.rpa.domain.assistant.AssistantPrincipal;
import com.ruoyi.ai.plugin.rpa.domain.assistant.AssistantReply;
import com.ruoyi.ai.plugin.rpa.persistence.ApmsAssistantLogMapper;

/**
 * AssistantStreamService 两阶段状态机纯服务层测试。
 *
 * <p>只使用内存 Mapper 与可控制 SseEmitter，不启动 Spring、不连接数据库。
 * 数据库条件更新的语义由 {@link InMemoryLogMapper} 在同一把锁内模拟。
 */
class AssistantStreamServiceTest
{
    private static final long WAIT_SECONDS = 8;

    private AssistantStreamService service;
    private InMemoryLogMapper mapper;
    private TrackingExecutor streamExecutor;
    private ScheduledExecutorService scheduler;

    @BeforeEach
    void setUp() throws Exception
    {
        service = new AssistantStreamService();
        mapper = new InMemoryLogMapper();
        streamExecutor = new TrackingExecutor();
        streamExecutor.setCorePoolSize(2);
        streamExecutor.setMaxPoolSize(8);
        streamExecutor.setQueueCapacity(100);
        streamExecutor.initialize();
        scheduler = Executors.newScheduledThreadPool(1);

        inject("assistantLogMapper", mapper);
        inject("streamExecutor", streamExecutor);
        inject("scheduler", scheduler);
    }

    @AfterEach
    void tearDown()
    {
        scheduler.shutdownNow();
        streamExecutor.shutdown();
    }

    @Test
    void controlledDialogPersistsSuccessBeforeDone() throws Exception
    {
        Run run = start(reply("openDialog"));

        assertTrue(run.emitter.awaitCompletion());
        run.awaitWorker();

        assertEquals(Arrays.asList("meta", "delta", "action", "done"), run.emitter.eventNames());
        ApmsAssistantLog row = mapper.onlyRow();
        assertEquals("success", row.getStatus());
        assertEquals("athlete-add-dialog", com.alibaba.fastjson2.JSON.parseObject(row.getActionJson())
                .getString("dialogKey"));
        assertEquals(1, mapper.successUpdates.get());
    }

    @Test
    void controlledDialogInsertFailureSuppressesActionAndDone() throws Exception
    {
        mapper.failInsertOnceForStatus = "processing";
        Run run = start(reply("openDialog"));

        assertTrue(run.emitter.awaitCompletion());
        run.awaitWorker();

        List<String> names = run.emitter.eventNames();
        assertTrue(names.contains("delta"), "正文仍应发送");
        assertFalse(names.contains("action"), "审计行未持久化时不得下发可确认动作: " + names);
        assertFalse(names.contains("done"), "受控动作不得伪装 success/done: " + names);
        assertTrue(names.contains("error"), "应以 AUDIT_UNAVAILABLE 结束");
        assertTrue(run.emitter.containsText("受控打开动作已暂停"));
        assertEquals("aborted", mapper.onlyRow().getStatus());
    }

    @Test
    void navigateInsertFailureKeepsUsabilityAndDoesNotClaimSuccess() throws Exception
    {
        mapper.failInsertOnceForStatus = "processing";
        Run run = start(reply("navigate"));

        assertTrue(run.emitter.awaitCompletion());
        run.awaitWorker();

        List<String> names = run.emitter.eventNames();
        assertTrue(names.contains("action"), "navigate 不依赖回执审计，不应被抑制");
        assertTrue(names.contains("done"), "纯导航在审计故障时仍应完成回答");
        assertEquals("aborted", mapper.onlyRow().getStatus());
    }

    @Test
    void successUpdateRetriesThenSendsDone() throws Exception
    {
        mapper.successFailuresLeft.set(2);
        Run run = start(reply("openDialog"));

        assertTrue(run.emitter.awaitCompletion());
        run.awaitWorker();

        assertEquals(Arrays.asList("meta", "delta", "action", "done"), run.emitter.eventNames());
        assertEquals("success", mapper.onlyRow().getStatus());
        assertEquals(3, mapper.successUpdates.get());
    }

    @Test
    void exhaustedSuccessUpdateFailureDoesNotSendDoneOrSuccess() throws Exception
    {
        mapper.successFailuresLeft.set(3);
        Run run = start(reply("openDialog"));

        assertTrue(run.emitter.awaitCompletion());
        run.awaitWorker();

        List<String> names = run.emitter.eventNames();
        assertFalse(names.contains("done"));
        assertTrue(names.contains("action"), "action 已发出，失败发生在 done 收敛阶段");
        assertEquals("aborted", mapper.onlyRow().getStatus());
        assertEquals(3, mapper.successUpdates.get());
    }

    @Test
    void timeoutBeforeProcessingInsertWinsAndWorkerCannotEmit() throws Exception
    {
        CountDownLatch providerEntered = new CountDownLatch(1);
        CountDownLatch releaseProvider = new CountDownLatch(1);
        AssistantReply blockedReply = reply("openDialog");
        Run run = start((request, principal) -> {
            providerEntered.countDown();
            await(releaseProvider);
            return blockedReply;
        });

        assertTrue(providerEntered.await(WAIT_SECONDS, TimeUnit.SECONDS));
        run.emitter.timeout();
        releaseProvider.countDown();
        run.awaitWorker();

        assertEquals(Collections.emptyList(), run.emitter.eventNames());
        assertEquals("error", mapper.onlyRow().getStatus());
        assertEquals("TIMEOUT", mapper.onlyRow().getErrorMsg());
    }

    @Test
    void timeoutBetweenDeltaAndActionPreventsActionAndDone() throws Exception
    {
        Run run = start(reply("openDialog"), emitter -> emitter.afterEvent = event -> {
            if ("delta".equals(event.name))
            {
                emitter.timeout();
            }
        });

        run.awaitWorker();
        assertFalse(run.emitter.awaitCompletion(200));
        assertEquals(Arrays.asList("meta", "delta"), run.emitter.eventNames());
        assertEquals("error", mapper.onlyRow().getStatus());
    }

    @Test
    void timeoutDuringActionSendAllowsOnlyInFlightEventThenStops() throws Exception
    {
        Run run = start(reply("openDialog"), emitter -> emitter.beforeEvent = event -> {
            if ("action".equals(event.name))
            {
                emitter.timeout();
            }
        });

        run.awaitWorker();
        assertEquals(Arrays.asList("meta", "delta", "action"), run.emitter.eventNames());
        assertEquals("error", mapper.onlyRow().getStatus());
    }

    @Test
    void timeoutDuringActionSendWaitsForInFlightSendThenBlocksLaterEvents() throws Exception
    {
        CountDownLatch actionEntered = new CountDownLatch(1);
        CountDownLatch releaseAction = new CountDownLatch(1);
        AtomicReference<Future<?>> timeoutFuture = new AtomicReference<>();
        ExecutorService callbackPool = Executors.newSingleThreadExecutor();
        mapper.successZeroRowsLeft.set(1);
        try
        {
            Run run = start(reply("openDialog"), emitter -> emitter.beforeEvent = event -> {
                if ("action".equals(event.name))
                {
                    actionEntered.countDown();
                    await(releaseAction);
                }
            });

            assertTrue(actionEntered.await(WAIT_SECONDS, TimeUnit.SECONDS));
            timeoutFuture.set(callbackPool.submit(run.emitter::timeout));
            Thread.sleep(100);
            assertFalse(timeoutFuture.get().isDone(), "回调必须等待 action 的检查+发送临界区结束");

            releaseAction.countDown();
            timeoutFuture.get().get(WAIT_SECONDS, TimeUnit.SECONDS);
            run.awaitWorker();

            assertEquals(Arrays.asList("meta", "delta", "action"), run.emitter.eventNames());
            assertEquals("error", mapper.onlyRow().getStatus());
        }
        finally
        {
            releaseAction.countDown();
            callbackPool.shutdownNow();
        }
    }

    @Test
    void doneSendFailureCorrectsPersistedSuccessToAborted() throws Exception
    {
        Run run = start(reply("openDialog"), emitter -> emitter.failEvent = "done");

        run.awaitWorker();

        assertFalse(run.emitter.eventNames().contains("done"));
        assertEquals("aborted", mapper.onlyRow().getStatus());
        assertEquals("done-send-failed", mapper.onlyRow().getErrorMsg());
    }

    @Test
    void sendIOExceptionConvergesAborted() throws Exception
    {
        Run run = start(reply("openDialog"), emitter -> emitter.failEvent = "action");

        run.awaitWorker();
        List<String> names = run.emitter.eventNames();
        assertEquals(Arrays.asList("meta", "delta"), names);
        assertEquals("aborted", mapper.onlyRow().getStatus());
        assertEquals("client-disconnected", mapper.onlyRow().getErrorMsg());
    }

    @Test
    void terminalUpdateRetriesThenPersistsTimeoutError() throws Exception
    {
        mapper.terminalFailuresLeft.set(2);
        CountDownLatch providerEntered = new CountDownLatch(1);
        CountDownLatch releaseProvider = new CountDownLatch(1);
        Run run = start((request, principal) -> {
            providerEntered.countDown();
            await(releaseProvider);
            return reply("openDialog");
        });

        assertTrue(providerEntered.await(WAIT_SECONDS, TimeUnit.SECONDS));
        run.emitter.timeout();
        releaseProvider.countDown();
        run.awaitWorker();

        ApmsAssistantLog row = mapper.onlyRow();
        assertEquals("error", row.getStatus());
        assertEquals(3, mapper.terminalUpdates.get());
    }

    @Test
    void exhaustedTerminalUpdateFailureLeavesProcessingAndStopsEvents() throws Exception
    {
        mapper.terminalFailuresLeft.set(3);
        Run run = start(reply("openDialog"), emitter -> emitter.afterEvent = event -> {
            if ("meta".equals(event.name))
            {
                emitter.timeout();
            }
        });

        run.awaitWorker();
        assertEquals(Collections.singletonList("meta"), run.emitter.eventNames());
        assertEquals("processing", mapper.onlyRow().getStatus());
        assertEquals(3, mapper.terminalUpdates.get());
    }

    @Test
    void twentyDeterministicInsertRaceRoundsLeaveOneTerminalRow() throws Exception
    {
        ExecutorService callbackPool = Executors.newSingleThreadExecutor();
        try
        {
            for (int round = 0; round < 20; round++)
            {
                final boolean processingCommitsFirst = round < 10;
                Set<String> beforeIds = new HashSet<>(mapper.rows.keySet());

                CountDownLatch processingAtInsert = new CountDownLatch(1);
                CountDownLatch errorAtInsert = new CountDownLatch(1);
                CountDownLatch releaseProcessing = new CountDownLatch(1);
                CountDownLatch releaseError = new CountDownLatch(1);
                CountDownLatch processingCommitted = new CountDownLatch(1);
                CountDownLatch errorCommitted = new CountDownLatch(1);

                mapper.beforeInsert = row -> {
                    if ("processing".equals(row.getStatus()))
                    {
                        processingAtInsert.countDown();
                        await(releaseProcessing);
                    }
                    else if ("error".equals(row.getStatus()))
                    {
                        errorAtInsert.countDown();
                        await(releaseError);
                    }
                };
                mapper.afterInsert = row -> {
                    if ("processing".equals(row.getStatus()))
                    {
                        processingCommitted.countDown();
                    }
                    else if ("error".equals(row.getStatus()))
                    {
                        errorCommitted.countDown();
                    }
                };

                Run run = start(reply("openDialog"));
                assertTrue(processingAtInsert.await(WAIT_SECONDS, TimeUnit.SECONDS));
                Future<?> timeoutFuture = callbackPool.submit(run.emitter::timeout);
                assertTrue(errorAtInsert.await(WAIT_SECONDS, TimeUnit.SECONDS),
                        "PENDING 阶段断连应先尝试补偿 error insert");

                if (processingCommitsFirst)
                {
                    releaseProcessing.countDown();
                    assertTrue(processingCommitted.await(WAIT_SECONDS, TimeUnit.SECONDS));
                    releaseError.countDown();
                }
                else
                {
                    releaseError.countDown();
                    assertTrue(errorCommitted.await(WAIT_SECONDS, TimeUnit.SECONDS));
                    releaseProcessing.countDown();
                }

                timeoutFuture.get(WAIT_SECONDS, TimeUnit.SECONDS);
                run.awaitWorker();

                Set<String> newIds = new HashSet<>(mapper.rows.keySet());
                newIds.removeAll(beforeIds);
                assertEquals(1, newIds.size(), "第 " + round + " 轮必须恰好新增一条消息");
                String messageId = newIds.iterator().next();
                ApmsAssistantLog row = mapper.rows.get(messageId);
                assertEquals("error", row.getStatus());
                assertEquals(2, mapper.insertAttemptsFor(messageId),
                        "processing 与补偿插入应各尝试一次");
                assertEquals(1, mapper.duplicateInsertsFor(messageId),
                        "后提交方必须撞唯一键并走重读/条件更新");
                assertEquals(Collections.emptyList(), run.emitter.eventNames());
            }
        }
        finally
        {
            mapper.beforeInsert = null;
            mapper.afterInsert = null;
            callbackPool.shutdownNow();
        }
    }

    private Run start(AssistantReply reply) throws Exception
    {
        return start((request, principal) -> reply, emitter -> { });
    }

    private Run start(AssistantReply reply, Consumer<TestEmitter> customizer) throws Exception
    {
        return start((request, principal) -> reply, customizer);
    }

    private Run start(AssistantProviderForTest provider) throws Exception
    {
        return start(provider, emitter -> { });
    }

    private Run start(AssistantProviderForTest provider, Consumer<TestEmitter> customizer) throws Exception
    {
        inject("assistantProvider", (com.ruoyi.ai.plugin.rpa.service.AssistantProvider) provider::reply);
        TestEmitter emitter = new TestEmitter();
        customizer.accept(emitter);
        AssistantChatRequest request = new AssistantChatRequest();
        request.setSessionId("session-test");
        request.setMessage("测试动作");
        AssistantPrincipal principal = new AssistantPrincipal(100L, "tester",
                Collections.emptySet(), Collections.emptySet(), Collections.emptyList());

        streamExecutor.prepareForRun();
        service.streamChat(request, principal, emitter);
        return new Run(emitter, streamExecutor.workerDone);
    }

    private AssistantReply reply(String actionType)
    {
        AssistantAction action = new AssistantAction();
        action.setType(actionType);
        action.setPath("/athletes/roster");
        action.setLabel("新建运动员档案");
        if ("openDialog".equals(actionType))
        {
            action.setDialogKey("athlete-add-dialog");
            action.setConfirm(Boolean.TRUE);
        }
        return new AssistantReply("test-intent", "测试回答", action);
    }

    private void inject(String fieldName, Object value) throws Exception
    {
        Field field = AssistantStreamService.class.getDeclaredField(fieldName);
        field.setAccessible(true);
        field.set(service, value);
    }

    private static void await(CountDownLatch latch)
    {
        try
        {
            assertTrue(latch.await(WAIT_SECONDS, TimeUnit.SECONDS));
        }
        catch (InterruptedException e)
        {
            Thread.currentThread().interrupt();
            throw new AssertionError(e);
        }
    }

    private static void waitUntil(BooleanSupplier condition) throws InterruptedException
    {
        long deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(WAIT_SECONDS);
        while (!condition.getAsBoolean())
        {
            if (System.nanoTime() > deadline)
            {
                throw new AssertionError("等待条件超时");
            }
            Thread.sleep(10);
        }
    }

    @FunctionalInterface
    private interface AssistantProviderForTest
    {
        AssistantReply reply(AssistantChatRequest request, AssistantPrincipal principal);
    }

    private static final class Run
    {
        private final TestEmitter emitter;
        private final CountDownLatch workerDone;

        private Run(TestEmitter emitter, CountDownLatch workerDone)
        {
            this.emitter = emitter;
            this.workerDone = workerDone;
        }

        private void awaitWorker() throws InterruptedException
        {
            assertTrue(workerDone.await(WAIT_SECONDS, TimeUnit.SECONDS), "SSE 工作线程未结束");
        }
    }

    private static final class TrackingExecutor extends ThreadPoolTaskExecutor
    {
        private volatile CountDownLatch workerDone = new CountDownLatch(1);

        private void prepareForRun()
        {
            workerDone = new CountDownLatch(1);
        }

        @Override
        public void execute(Runnable task)
        {
            CountDownLatch current = workerDone;
            super.execute(() -> {
                try
                {
                    task.run();
                }
                finally
                {
                    current.countDown();
                }
            });
        }
    }

    /** 不依赖 Spring MVC Handler 的 SseEmitter；直接解析 builder 中的事件名和数据对象。 */
    private static final class TestEmitter extends SseEmitter
    {
        private static final Pattern EVENT_NAME = Pattern.compile("event:([^\\n]+)");

        private final List<Event> events = Collections.synchronizedList(new ArrayList<>());
        private final List<Runnable> timeoutCallbacks = new CopyOnWriteArrayList<>();
        private final List<Runnable> completionCallbacks = new CopyOnWriteArrayList<>();
        private final List<Consumer<Throwable>> errorCallbacks = new CopyOnWriteArrayList<>();
        private final CountDownLatch completion = new CountDownLatch(1);
        private final AtomicInteger completionOnce = new AtomicInteger();
        private volatile Consumer<Event> beforeEvent;
        private volatile Consumer<Event> afterEvent;
        private volatile String failEvent;

        @Override
        public synchronized void send(SseEventBuilder builder) throws IOException
        {
            String rawPrefix = "";
            Object payload = null;
            for (DataWithMediaType item : builder.build())
            {
                Object data = item.getData();
                if (data instanceof String text)
                {
                    rawPrefix += text;
                }
                else
                {
                    payload = data;
                }
            }
            Matcher matcher = EVENT_NAME.matcher(rawPrefix);
            String name = matcher.find() ? matcher.group(1).trim() : "message";
            Event event = new Event(name, payload, rawPrefix);
            if (beforeEvent != null)
            {
                beforeEvent.accept(event);
            }
            if (name.equals(failEvent))
            {
                throw new IOException("simulated disconnect");
            }
            events.add(event);
            if (afterEvent != null)
            {
                afterEvent.accept(event);
            }
        }

        @Override
        public void complete()
        {
            if (completionOnce.compareAndSet(0, 1))
            {
                for (Runnable callback : completionCallbacks)
                {
                    callback.run();
                }
                completion.countDown();
            }
        }

        @Override
        public void completeWithError(Throwable ex)
        {
            errorCallbacks.forEach(callback -> callback.accept(ex));
            completion.countDown();
        }

        @Override
        public void onTimeout(Runnable callback)
        {
            timeoutCallbacks.add(callback);
        }

        @Override
        public void onCompletion(Runnable callback)
        {
            completionCallbacks.add(callback);
        }

        @Override
        public void onError(Consumer<Throwable> callback)
        {
            errorCallbacks.add(callback);
        }

        private void timeout()
        {
            for (Runnable callback : timeoutCallbacks)
            {
                callback.run();
            }
        }

        private boolean awaitCompletion() throws InterruptedException
        {
            return completion.await(WAIT_SECONDS, TimeUnit.SECONDS);
        }

        private boolean awaitCompletion(long timeoutMs) throws InterruptedException
        {
            return completion.await(timeoutMs, TimeUnit.MILLISECONDS);
        }

        private List<String> eventNames()
        {
            synchronized (events)
            {
                return events.stream().map(event -> event.name()).toList();
            }
        }

        private boolean containsText(String text)
        {
            synchronized (events)
            {
                return events.stream().anyMatch(event -> String.valueOf(event.payload).contains(text));
            }
        }
    }

    private record Event(String name, Object payload, String raw) { }

    /** 以 messageId 为唯一键，并在锁内实现 processing -> 目标终态的条件更新。 */
    private static final class InMemoryLogMapper implements ApmsAssistantLogMapper
    {
        private final Map<String, ApmsAssistantLog> rows = new ConcurrentHashMap<>();
        private final Map<String, AtomicInteger> insertAttempts = new ConcurrentHashMap<>();
        private final Map<String, AtomicInteger> duplicateInserts = new ConcurrentHashMap<>();
        private final AtomicInteger successUpdates = new AtomicInteger();
        private final AtomicInteger terminalUpdates = new AtomicInteger();
        private final AtomicInteger successFailuresLeft = new AtomicInteger();
        private final AtomicInteger successZeroRowsLeft = new AtomicInteger();
        private final AtomicInteger terminalFailuresLeft = new AtomicInteger();
        private volatile String failInsertOnceForStatus;
        private volatile Consumer<ApmsAssistantLog> beforeInsert;
        private volatile Consumer<ApmsAssistantLog> afterInsert;

        @Override
        public int insert(ApmsAssistantLog row)
        {
            String messageId = row.getMessageId();
            insertAttempts.computeIfAbsent(messageId, key -> new AtomicInteger()).incrementAndGet();
            // 故障注入发生在“数据库调用”之前，不能让测试屏障阻断双方进入 insert。
            String failStatus = failInsertOnceForStatus;
            if ("processing".equals(failStatus) && "processing".equals(row.getStatus()))
            {
                failInsertOnceForStatus = null;
                throw new IllegalStateException("simulated processing insert failure");
            }
            Consumer<ApmsAssistantLog> hook = beforeInsert;
            if (hook != null)
            {
                hook.accept(row);
            }
            synchronized (rows)
            {
                if (rows.containsKey(messageId))
                {
                    duplicateInserts.computeIfAbsent(messageId, key -> new AtomicInteger()).incrementAndGet();
                    throw new DuplicateKeyException("duplicate message_id");
                }
                rows.put(messageId, copy(row));
            }
            Consumer<ApmsAssistantLog> afterHook = afterInsert;
            if (afterHook != null)
            {
                afterHook.accept(row);
            }
            return 1;
        }

        @Override
        public ApmsAssistantLog selectByMessageId(String messageId)
        {
            ApmsAssistantLog row = rows.get(messageId);
            return row == null ? null : copy(row);
        }

        @Override
        public int updateStatusIfCurrent(String messageId, String expected, String next, String errorMsg)
        {
            if ("success".equals(next))
            {
                successUpdates.incrementAndGet();
                if (successFailuresLeft.getAndUpdate(value -> value > 0 ? value - 1 : 0) > 0)
                {
                    throw new IllegalStateException("simulated success update failure");
                }
                if (successZeroRowsLeft.getAndUpdate(value -> value > 0 ? value - 1 : 0) > 0)
                {
                    return 0;
                }
            }
            else
            {
                terminalUpdates.incrementAndGet();
                if (terminalFailuresLeft.getAndUpdate(value -> value > 0 ? value - 1 : 0) > 0)
                {
                    throw new IllegalStateException("simulated terminal update failure");
                }
            }
            synchronized (rows)
            {
                ApmsAssistantLog row = rows.get(messageId);
                if (row == null || !expected.equals(row.getStatus()))
                {
                    return 0;
                }
                row.setStatus(next);
                row.setErrorMsg(errorMsg);
                return 1;
            }
        }

        private ApmsAssistantLog onlyRow() throws InterruptedException
        {
            waitUntil(() -> rows.size() == 1);
            assertEquals(1, rows.size());
            return rows.values().iterator().next();
        }

        private int insertAttemptsFor(String messageId)
        {
            return insertAttempts.getOrDefault(messageId, new AtomicInteger()).get();
        }

        private int duplicateInsertsFor(String messageId)
        {
            return duplicateInserts.getOrDefault(messageId, new AtomicInteger()).get();
        }

        private static ApmsAssistantLog copy(ApmsAssistantLog source)
        {
            ApmsAssistantLog target = new ApmsAssistantLog();
            target.setId(source.getId());
            target.setSessionId(source.getSessionId());
            target.setMessageId(source.getMessageId());
            target.setUserId(source.getUserId());
            target.setUserName(source.getUserName());
            target.setQuestion(source.getQuestion());
            target.setAnswer(source.getAnswer());
            target.setIntent(source.getIntent());
            target.setActionJson(source.getActionJson());
            target.setProvider(source.getProvider());
            target.setStatus(source.getStatus());
            target.setErrorMsg(source.getErrorMsg());
            target.setCreateTime(source.getCreateTime());
            return target;
        }
    }
}
