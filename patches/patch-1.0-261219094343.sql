-- ======================================================================
-- patch-1.0-261219094343
-- M3 受控动作（第一批）审计与状态机配套 DDL
--
-- 内容：
--   1) MySQL 版本守卫：CHECK 约束需 8.0.16+ 才强制执行；低版本在首条
--      PREPARE 语句引用不存在的哨兵表，errno 1146 中止，后续 DDL 不执行。
--      应用层 DTO 校验是任何版本下的主防线，CHECK 仅为纵深防御。
--   2) 新建 apms_assistant_action_log：受控动作的客户端回执（confirmed +
--      result 两个正交字段，完整合法组合由 chk_action_decision 限定）。
--   3) 幂等放宽 apms_assistant_log.chk_assistant_status，加入 processing
--      （SSE 两阶段状态机的瞬态），原 success/error/aborted 保留。
--
-- 幂等：CREATE TABLE IF NOT EXISTS；CHECK 放宽先查 information_schema，
--       已含 processing 时跳过 ALTER，可重复执行。
-- 执行：由用户本人执行（Agent 不连数据库）；执行前按部署规范备份相关表。
-- ======================================================================

SET NAMES utf8mb4;

-- ----------------------------------------------------------------------
-- 1) MySQL >= 8.0.16 版本守卫（不达标即在此中止）
-- ----------------------------------------------------------------------
SET @v := VERSION();
SET @major := CAST(SUBSTRING_INDEX(@v, '.', 1) AS UNSIGNED);
SET @minor := CAST(SUBSTRING_INDEX(SUBSTRING_INDEX(@v, '.', 2), '.', -1) AS UNSIGNED);
SET @patch := CAST(SUBSTRING_INDEX(SUBSTRING_INDEX(@v, '-', 1), '.', -1) AS UNSIGNED);
SELECT CONCAT('MySQL version guard: ', @v) AS guard;
SET @ok := IF(@major > 8 OR (@major = 8 AND (@minor > 0 OR @patch >= 16)), 1, 0);
SET @sql := IF(@ok = 1,
  'SELECT ''mysql >= 8.0.16, CHECK enforced'' AS msg',
  'SELECT 1 FROM `__requires_mysql_8_0_16_or_newer_check_constraints__`');
PREPARE stmt FROM @sql;
EXECUTE stmt;
DEALLOCATE PREPARE stmt;

-- ----------------------------------------------------------------------
-- 2) 受控动作客户端回执表
-- ----------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS apms_assistant_action_log (
  id           bigint       NOT NULL AUTO_INCREMENT COMMENT '主键',
  session_id   varchar(64)  NOT NULL COMMENT '会话关联标识：复制自服务端原始消息，原始值由客户端生成并经 UUID v4 校验，不作身份认证或权限依据',
  message_id   varchar(64)  NOT NULL COMMENT '关联 apms_assistant_log.message_id（不建硬外键）',
  user_id      bigint       NOT NULL COMMENT '用户ID（取自登录态）',
  user_name    varchar(64)  DEFAULT NULL COMMENT '用户名（取自登录态）',
  action_type  varchar(32)  NOT NULL COMMENT '动作类型（解析自服务端 action_json）',
  action_key   varchar(64)  NOT NULL COMMENT '语义键 dialogKey（解析自服务端 action_json）',
  action_json  json         DEFAULT NULL COMMENT '动作快照（服务端原始 action_json 原样落库）',
  confirmed    char(1)      NOT NULL DEFAULT '0' COMMENT '用户决策：1=点击确认执行，0=点击取消',
  result       varchar(20)  NOT NULL COMMENT '客户端上报的执行终态：opened/cancelled/failed/no-perm；不是业务写入成功证据',
  error_msg    varchar(500) DEFAULT NULL COMMENT '失败原因（客户端上报，仅排障参考）',
  create_time  datetime     NOT NULL DEFAULT CURRENT_TIMESTAMP COMMENT '创建时间',
  PRIMARY KEY (id),
  UNIQUE KEY uk_message_id (message_id),
  KEY idx_action_user_time (user_id, create_time),
  CONSTRAINT chk_action_confirmed CHECK (confirmed IN ('0','1')),
  CONSTRAINT chk_action_result CHECK (result IN ('opened','cancelled','failed','no-perm')),
  CONSTRAINT chk_action_decision CHECK (
    (confirmed = '0' AND result = 'cancelled')
    OR
    (confirmed = '1' AND result IN ('opened','failed','no-perm'))
  )
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COMMENT='RPA助手受控动作客户端回执审计日志';

-- ----------------------------------------------------------------------
-- 3) apms_assistant_log 状态 CHECK 加入 processing（幂等）
--    仅当 chk_assistant_status 存在且 CHECK_CLAUSE 尚未包含 processing 时 ALTER。
--    若历史环境该约束缺失（低版本/手工建表差异），@need=0 跳过，不凭空补建，
--    避免与既有未知定义冲突；应用层状态值由代码保证。
-- ----------------------------------------------------------------------
-- 注意：CHECK_CONSTRAINTS 只有 CONSTRAINT_SCHEMA/CONSTRAINT_NAME/CHECK_CLAUSE，
-- 表名在 TABLE_CONSTRAINTS 中，必须关联，否则 Unknown column 'table_name'。
SET @need := (SELECT COUNT(1)
                FROM information_schema.CHECK_CONSTRAINTS cc
                JOIN information_schema.TABLE_CONSTRAINTS tc
                  ON tc.CONSTRAINT_SCHEMA = cc.CONSTRAINT_SCHEMA
                 AND tc.CONSTRAINT_NAME = cc.CONSTRAINT_NAME
                 AND tc.CONSTRAINT_TYPE = 'CHECK'
               WHERE cc.CONSTRAINT_SCHEMA = DATABASE()
                 AND tc.TABLE_NAME = 'apms_assistant_log'
                 AND cc.CONSTRAINT_NAME = 'chk_assistant_status'
                 AND cc.CHECK_CLAUSE NOT LIKE '%processing%');
SET @ddl := IF(@need = 1,
  'ALTER TABLE apms_assistant_log DROP CHECK chk_assistant_status, ADD CONSTRAINT chk_assistant_status CHECK (status IN (''success'',''error'',''aborted'',''processing''))',
  'SELECT ''chk_assistant_status already includes processing (or absent), skipped'' AS msg');
PREPARE stmt FROM @ddl;
EXECUTE stmt;
DEALLOCATE PREPARE stmt;

-- ----------------------------------------------------------------------
-- 验收查询（手工执行，不属于幂等变更）：
--   SELECT VERSION();
--   SELECT cc.constraint_name, cc.CHECK_CLAUSE
--     FROM information_schema.CHECK_CONSTRAINTS cc
--     JOIN information_schema.TABLE_CONSTRAINTS tc
--       ON tc.CONSTRAINT_SCHEMA = cc.CONSTRAINT_SCHEMA
--      AND tc.CONSTRAINT_NAME = cc.CONSTRAINT_NAME
--    WHERE cc.CONSTRAINT_SCHEMA = DATABASE()
--      AND tc.TABLE_NAME = 'apms_assistant_action_log';
--   SELECT cc.constraint_name, cc.CHECK_CLAUSE
--     FROM information_schema.CHECK_CONSTRAINTS cc
--     JOIN information_schema.TABLE_CONSTRAINTS tc
--       ON tc.CONSTRAINT_SCHEMA = cc.CONSTRAINT_SCHEMA
--      AND tc.CONSTRAINT_NAME = cc.CONSTRAINT_NAME
--    WHERE cc.CONSTRAINT_SCHEMA = DATABASE()
--      AND tc.TABLE_NAME = 'apms_assistant_log'
--      AND cc.constraint_name = 'chk_assistant_status';
--   -- 非法组合应被拒绝（errno 3819），验证后清理：
--   -- INSERT INTO apms_assistant_action_log
--   --   (session_id,message_id,user_id,action_type,action_key,confirmed,result)
--   -- VALUES (UUID(),'__chk_probe__',1,'openDialog','probe','1','cancelled');
-- ----------------------------------------------------------------------
