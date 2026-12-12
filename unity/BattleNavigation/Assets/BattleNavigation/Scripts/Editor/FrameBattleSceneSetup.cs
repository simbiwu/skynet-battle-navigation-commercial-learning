// 职责：为 Battle_1001 Authoring 场景准备第三课帧同步运行入口。
// 边界：只接入 Unity 客户端控制器并停用会争用表现的回放/状态同步组件；不启动 Server、不保存场景。
// 输入/输出：当前打开的 Battle_1001 场景 -> 可按 Play 运行的 FrameBattleController。
// 生命周期：通过 Unity Editor 菜单显式执行；重复执行复用现有帧同步控制器。
#if UNITY_EDITOR
using BattleNavigation.FrameSync;
using UnityEditor;
using UnityEditor.SceneManagement;
using UnityEngine;
using UnityEngine.SceneManagement;

namespace BattleNavigation.Client.Editor
{
    /// <summary>把帧同步客户端控制器接入当前 Battle_1001 场景，方便重复联调。</summary>
    public static class FrameBattleSceneSetup
    {
        private const string BattleScenePath = "Assets/BattleNavigation/Scenes/Battle_1001.unity";
        private const string ReplayRuntimeName = "BattleReplayRuntime";
        private const string FrameRuntimeName = "FrameBattleRuntime";
        private const string MenuPath = "Tools/战斗导航/帧同步/接入 Battle_1001 场景";

        /// <summary>在当前 Battle_1001 场景中幂等接入帧同步控制器。</summary>
        /// <remarks>本命令不保存场景；需要持久保存时由使用者在 Unity 中显式保存。</remarks>
        [MenuItem(MenuPath, false, 120)]
        public static void PrepareFrameBattle()
        {
            Scene scene = SceneManager.GetActiveScene();
            FrameBattleController controller = FindFrameBattleController(scene);

            if (controller == null)
            {
                GameObject runtime = FindSceneObject(scene, ReplayRuntimeName);
                if (runtime == null)
                {
                    runtime = new GameObject(FrameRuntimeName);
                    SceneManager.MoveGameObjectToScene(runtime, scene);
                    Undo.RegisterCreatedObjectUndo(runtime, "创建帧同步运行入口");
                }

                controller = Undo.AddComponent<FrameBattleController>(runtime);
            }
            else if (!controller.enabled)
            {
                Undo.RecordObject(controller, "启用帧同步控制器");
                controller.enabled = true;
            }

            DisableOtherBattleDrivers(scene, controller);
            EditorSceneManager.MarkSceneDirty(scene);
            Selection.activeGameObject = controller.gameObject;
            EditorGUIUtility.PingObject(controller.gameObject);

            Debug.Log("FRAME_SYNC_READY：场景已接入帧同步控制器。点击 Unity 顶部 Play 运行；连接地址为 127.0.0.1:19021。场景尚未保存。");
        }

        /// <summary>只在 Battle_1001 编辑场景且未进入 Play Mode 时启用菜单。</summary>
        [MenuItem(MenuPath, true)]
        public static bool CanPrepareFrameBattle()
        {
            return !EditorApplication.isPlayingOrWillChangePlaymode &&
                   SceneManager.GetActiveScene().path == BattleScenePath;
        }

        private static FrameBattleController FindFrameBattleController(Scene scene)
        {
            foreach (GameObject root in scene.GetRootGameObjects())
            {
                FrameBattleController controller =
                    root.GetComponentInChildren<FrameBattleController>(true);
                if (controller != null)
                {
                    return controller;
                }
            }

            return null;
        }

        private static GameObject FindSceneObject(Scene scene, string objectName)
        {
            foreach (GameObject root in scene.GetRootGameObjects())
            {
                if (root.name == objectName)
                {
                    return root;
                }
            }

            return null;
        }

        private static void DisableOtherBattleDrivers(Scene scene, FrameBattleController frameController)
        {
            foreach (GameObject root in scene.GetRootGameObjects())
            {
                foreach (MonoBehaviour behaviour in root.GetComponentsInChildren<MonoBehaviour>(true))
                {
                    if (behaviour == null || behaviour == frameController)
                    {
                        continue;
                    }

                    string typeName = behaviour.GetType().Name;
                    string typeNamespace = behaviour.GetType().Namespace;
                    bool isReplayDriver = typeName == "BattleReplayRequester" ||
                                          typeName == "BattleReplayPlayer";
                    bool isStateSyncDriver = typeNamespace == "BattleNavigation.StateSync";
                    bool isExtraFrameSyncDriver = behaviour is FrameBattleController;
                    if ((isReplayDriver || isStateSyncDriver || isExtraFrameSyncDriver) && behaviour.enabled)
                    {
                        Undo.RecordObject(behaviour, "停用冲突的战斗客户端控制器");
                        behaviour.enabled = false;
                    }
                }
            }
        }
    }
}
#endif
