-- PaddyNet update (2026-12-02): test results WITH TTA, measured the same way as the app
-- (3 views: original, horizontal flip, 20% brighter; average of the softmax scores).
-- Same 1,004-image PaddyDoctor test set, run with retrain/evaluate_tflite.py on the .tflite files.
-- v1's earlier 95.62% came from a 6-view TTA in Colab; with the app's 3 views v1 gets 95.82%.
-- Run once after 01 to 07: SQL Editor > New query > paste all > Run. Safe to run again.

update public.model_versions set
  tta_accuracy = 0.9582,
  confusion_matrix_tta = '[[89,2,5,2],[3,338,10,3],[1,8,177,4],[4,0,0,358]]'
where version = 'mnv4s-v2';

update public.model_versions set
  tta_accuracy = 0.9582,
  confusion_matrix_tta = '[[90,0,4,4],[4,337,11,2],[3,5,177,5],[0,2,2,358]]'
where version = 'mnv4s-v1';
